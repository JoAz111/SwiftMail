// SPDX-License-Identifier: MIT

import Foundation

extension MailStore {
    @MainActor
    func openSelectedThread() {
        guard let selectedThread else { return }
        open(selectedThread)
    }

    func closeThread() {
        navigationRevision &+= 1
        clearOpenedThread()
    }

    func clearOpenedThread() {
        openedThreadLoadToken &+= 1
        openedThreadID = nil
        openedExternalThread = nil
        openedMessages = []
        openedAttachments = [:]
        hideReplyCard()
    }

    /// Reading-pane navigation must advance the opened document as well as the
    /// hidden list selection. Otherwise J/K changes the row id while WebKit keeps
    /// showing the previous email indefinitely.
    @MainActor
    func openNextThread(in candidates: [MailThread]? = nil) {
        guard let thread = adjacentThread(offset: 1, in: candidates) else { return }
        open(thread)
        selectionScrollTargetID = thread.id
    }

    @MainActor
    func openPreviousThread(in candidates: [MailThread]? = nil) {
        guard let thread = adjacentThread(offset: -1, in: candidates) else { return }
        open(thread)
        selectionScrollTargetID = thread.id
    }

    private func adjacentThread(offset: Int, in candidates: [MailThread]?) -> MailThread? {
        let projection = candidates ?? threads
        guard !projection.isEmpty else { return nil }
        guard let anchorID = openedThreadID ?? selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == anchorID })
        else {
            // Search and notification results can be opened without belonging
            // to the active inbox category. The first J/K press should return
            // to that visible projection instead of becoming a dead key.
            return offset > 0 ? projection.first : projection.last
        }
        guard projection.indices.contains(index + offset) else { return nil }
        return projection[index + offset]
    }

    func selectNext(in candidates: [MailThread]? = nil) {
        let projection = candidates ?? threads
        guard let selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == selectedThreadID }),
              projection.indices.contains(index + 1)
        else { return }
        navigationRevision &+= 1
        self.selectedThreadID = projection[index + 1].id
        selectionScrollTargetID = self.selectedThreadID
    }

    func selectPrevious(in candidates: [MailThread]? = nil) {
        let projection = candidates ?? threads
        guard let selectedThreadID,
              let index = projection.firstIndex(where: { $0.id == selectedThreadID }),
              index > 0
        else { return }
        navigationRevision &+= 1
        self.selectedThreadID = projection[index - 1].id
        selectionScrollTargetID = self.selectedThreadID
    }

    /// Keeps keyboard focus inside the exact list projection the user can see
    /// (not a hidden inbox category behind it).
    func reconcileSelection(among candidates: [MailThread]) {
        guard selectedThreadID.map({ id in candidates.contains { $0.id == id } }) != true else { return }
        navigationRevision &+= 1
        selectedThreadID = candidates.first?.id
    }
}
