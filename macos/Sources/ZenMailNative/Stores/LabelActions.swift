// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    @discardableResult
    func setLabel(
        _ label: GmailLabel,
        applied: Bool,
        threadID: MailThread.ID
    ) -> Task<Bool, Never> {
        guard !isTutorialMode,
              let accountID = visibleAccountID,
              !threadID.isEmpty,
              !label.id.isEmpty else { return Task { false } }
        let current = labelIDs(for: threadID).contains(label.id)
        guard current != applied else { return Task { true } }

        let key = LabelMutationKey(accountID: accountID, threadID: threadID, labelID: label.id)
        let appended = Self.appendingMutation(
            to: labelMutationStates[key],
            currentValue: current,
            desiredValue: applied
        )
        labelMutationStates[key] = appended.state
        let removal = selectedUserLabelID == label.id && !applied
            ? optimisticRemoval(of: threadID)
            : nil
        replaceLabelState(threadID: threadID, labelID: label.id, applied: applied)
        let requestID = uuid()
        return enqueueSerializedMutation(key: .label(key)) { @MainActor in
            let envelope = await self.execute(
                id: applied ? "applyLabel" : "removeLabel",
                input: LabelThreadInput(
                    schemaVersion: 1,
                    threadID: threadID,
                    labelID: label.id
                ),
                accountID: accountID,
                requestID: requestID,
                scope: .thread(accountID: accountID, threadID: threadID)
            )
            let succeeded: Bool
            if case .success(_, .mailboxMutation) = envelope.outcome,
               self.visibleAccountID == accountID {
                succeeded = true
            } else {
                succeeded = false
            }
            guard self.visibleAccountID == accountID,
                  let resolved = Self.resolvingMutation(
                      self.labelMutationStates[key],
                      token: appended.token,
                      succeeded: succeeded
                  ) else { return succeeded }
            self.labelMutationStates[key] = resolved.remaining
            self.replaceLabelState(
                threadID: threadID,
                labelID: label.id,
                applied: resolved.effectiveValue
            )
            if let removal, resolved.effectiveValue {
                self.restoreOptimisticRemoval(removal, accountID: accountID)
            }
            return succeeded
        }
    }

    @MainActor
    func createLabel(name: String, pastel: LabelPastel) -> Task<GmailLabel?, Never> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= 4_096,
              UserLabelVisibility.isVisibleName(trimmed),
              !userLabels.contains(where: {
                  $0.name.localizedCaseInsensitiveCompare(trimmed) == .orderedSame
              }),
              !isTutorialMode,
              let accountID = visibleAccountID
        else { return Task { nil } }

        let pendingID = "zen-pending-label-\(uuid().uuidString)"
        let pending = GmailLabel(
            id: pendingID,
            name: trimmed,
            colorHex: pastel.backgroundHex,
            unreadThreadCount: 0
        )
        pendingLabelIDs.insert(pendingID)
        userLabels.append(pending)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)

        return Task { @MainActor in
            do {
                let created = try await engine.createLabel(
                    name: trimmed,
                    backgroundColor: pastel.backgroundHex,
                    textColor: pastel.textHex,
                    accountID: accountID
                )
                pendingLabelIDs.remove(pendingID)
                replaceUserLabel(id: pendingID, with: created, accountID: accountID)
                persistLabelOrder(labelCache[accountID] ?? [], accountID: accountID)
                return created
            } catch {
                pendingLabelIDs.remove(pendingID)
                var cached = labelCache[accountID] ?? []
                cached.removeAll { $0.id == pendingID }
                labelCache[accountID] = cached
                if visibleAccountID == accountID {
                    userLabels = cached
                }
                persistLabelOrder(cached, accountID: accountID)
                return nil
            }
        }
    }

    @MainActor
    func setLabelColor(
        _ label: GmailLabel,
        pastel: LabelPastel
    ) -> Task<Bool, Never> {
        guard !pendingLabelIDs.contains(label.id),
              !isTutorialMode,
              let accountID = visibleAccountID,
              label.colorHex?.caseInsensitiveCompare(pastel.backgroundHex) != .orderedSame
        else { return Task { false } }

        let optimistic = GmailLabel(
            id: label.id,
            name: label.name,
            colorHex: pastel.backgroundHex,
            unreadThreadCount: label.unreadThreadCount
        )
        replaceUserLabel(id: label.id, with: optimistic, accountID: accountID)
        return Task { @MainActor in
            do {
                let updated = try await engine.updateLabelColor(
                    label,
                    backgroundColor: pastel.backgroundHex,
                    textColor: pastel.textHex,
                    accountID: accountID
                )
                replaceUserLabel(id: label.id, with: updated, accountID: accountID)
                return true
            } catch {
                replaceUserLabel(id: label.id, with: label, accountID: accountID)
                return false
            }
        }
    }

    @MainActor
    func deleteLabel(_ label: GmailLabel) -> Task<Bool, Never> {
        guard !pendingLabelIDs.contains(label.id),
              !isTutorialMode,
              let accountID = visibleAccountID,
              let index = userLabels.firstIndex(where: { $0.id == label.id })
        else { return Task { false } }

        pendingLabelIDs.insert(label.id)
        userLabels.remove(at: index)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
        threadCache.removeValue(forKey: Self.labelThreadCacheKey(label.id))
        if selectedUserLabelID == label.id {
            selectMailbox(.inbox)
        }

        return Task { @MainActor in
            do {
                try await engine.deleteLabel(label, accountID: accountID)
                pendingLabelIDs.remove(label.id)
                return true
            } catch {
                pendingLabelIDs.remove(label.id)
                guard visibleAccountID == accountID,
                      !userLabels.contains(where: { $0.id == label.id })
                else { return false }
                userLabels.insert(label, at: min(index, userLabels.count))
                labelCache[accountID] = userLabels
                persistLabelOrder(userLabels, accountID: accountID)
                return false
            }
        }
    }

    @MainActor
    func moveLabel(_ label: GmailLabel, by offset: Int) {
        guard let accountID = visibleAccountID,
              let source = userLabels.firstIndex(where: { $0.id == label.id })
        else { return }
        let destination = min(max(0, source + offset), userLabels.count - 1)
        guard source != destination else { return }
        let moved = userLabels.remove(at: source)
        userLabels.insert(moved, at: destination)
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
    }

    @MainActor
    func moveLabel(id: GmailLabel.ID, to targetID: GmailLabel.ID) {
        guard let accountID = visibleAccountID,
              let source = userLabels.firstIndex(where: { $0.id == id }),
              let target = userLabels.firstIndex(where: { $0.id == targetID }),
              source != target
        else { return }
        let moved = userLabels.remove(at: source)
        userLabels.insert(moved, at: min(target, userLabels.count))
        labelCache[accountID] = userLabels
        persistLabelOrder(userLabels, accountID: accountID)
    }

    @MainActor
    private func replaceUserLabel(
        id: GmailLabel.ID,
        with replacement: GmailLabel,
        accountID: Account.ID
    ) {
        var cached = labelCache[accountID]
            ?? (visibleAccountID == accountID ? userLabels : [])
        guard let index = cached.firstIndex(where: { $0.id == id }) else { return }
        cached[index] = replacement
        labelCache[accountID] = cached
        if visibleAccountID == accountID {
            userLabels = cached
        }
    }

    @MainActor
    func labelIDs(for threadID: MailThread.ID) -> [String] {
        threads.first(where: { $0.id == threadID })?.labelIDs
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0.labelIDs : nil }
            ?? []
    }

    @MainActor
    func isLabelApplied(_ label: GmailLabel, to threadID: MailThread.ID) -> Bool {
        labelIDs(for: threadID).contains(label.id)
    }

    @MainActor
    func appliedUserLabels(to threadID: MailThread.ID) -> [GmailLabel] {
        let applied = Set(labelIDs(for: threadID))
        return userLabels.filter { applied.contains($0.id) }
    }

    @MainActor
    private func replaceLabelState(
        threadID: MailThread.ID,
        labelID: String,
        applied: Bool
    ) {
        func updated(_ values: [String]) -> [String] {
            var set = Set(values)
            if applied { set.insert(labelID) } else { set.remove(labelID) }
            return set.sorted()
        }
        var sourceThread = threads.first(where: { $0.id == threadID })
            ?? openedExternalThread.flatMap { $0.id == threadID ? $0 : nil }
            ?? remoteSearchResults?.first(where: { $0.id == threadID })
        if var source = sourceThread {
            source.labelIDs = updated(source.labelIDs)
            sourceThread = source
        }
        for mailboxID in Array(threadCache.keys) {
            guard var cached = threadCache[mailboxID],
                  let index = cached.firstIndex(where: { $0.id == threadID }) else {
                continue
            }
            cached[index].labelIDs = updated(cached[index].labelIDs)
            threadCache[mailboxID] = cached
        }
        if let index = threads.firstIndex(where: { $0.id == threadID }) {
            threads[index].labelIDs = updated(threads[index].labelIDs)
            threadCache[currentThreadCacheKey] = threads
        }
        if openedExternalThread?.id == threadID {
            openedExternalThread?.labelIDs = updated(openedExternalThread?.labelIDs ?? [])
        }
        if let index = remoteSearchResults?.firstIndex(where: { $0.id == threadID }) {
            remoteSearchResults?[index].labelIDs = updated(remoteSearchResults?[index].labelIDs ?? [])
        }

        let smartViewKey = Self.labelThreadCacheKey(labelID)
        guard var smartThreads = threadCache[smartViewKey] else { return }
        if applied, let sourceThread,
           !smartThreads.contains(where: { $0.id == threadID }) {
            smartThreads.append(sourceThread)
            smartThreads.sort {
                let lhsDate = $0.date ?? .distantPast
                let rhsDate = $1.date ?? .distantPast
                return lhsDate == rhsDate ? $0.id < $1.id : lhsDate > rhsDate
            }
        } else if !applied {
            smartThreads.removeAll { $0.id == threadID }
        }
        threadCache[smartViewKey] = smartThreads
    }
}
