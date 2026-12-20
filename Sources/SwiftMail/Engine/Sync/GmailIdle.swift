// SPDX-License-Identifier: MIT

import Foundation
import Network

/// One passive Gmail connection per opted-in account. This layer knows nothing
/// about Gmail IDs, Core Data, message contents, mutations or notifications.
struct GmailIdle: Sendable {
    typealias Bearer = @Sendable (Account, Bool) async throws -> String?
    let bearer: Bearer
    var connect: @Sendable () -> NWConnection = {
        NWConnection(host: "imap.gmail.com", port: 993, using: .tls)
    }
    var renewal: Duration = .seconds(25 * 60)
    var retryFloor: TimeInterval = 2

    func listen(account: Account, hint: @escaping @Sendable () async -> Void) async {
        var retry = retryFloor
        var forceRefresh = false
        while !Task.isCancelled {
            let started = ContinuousClock.now
            do {
                guard let token = try await bearer(account, forceRefresh) else { return }
                try Task.checkCancellation()
                let channel = IMAPChannel(connect())
                try await channel.listen(email: account.email, token: token, renewal: renewal, hint: hint)
            } catch is CancellationError {
                return
            } catch IMAPFailure.unauthorized where !forceRefresh {
                // The server can reject a cached bearer before the local expiry.
                forceRefresh = true
                continue
            } catch {
                guard !Task.isCancelled else { return }
                // Never emit server text, mailbox names, user IDs or SASL data.
                AppLog.sync.info("IMAP unavailable. Scheduled Gmail sync remains active.")
            }
            forceRefresh = false
            if started.duration(to: .now) > .seconds(120) { retry = retryFloor }
            do { try await Task.sleep(for: .seconds(retry * Double.random(in: 0.8...1.2))) }
            catch { return }
            retry = min(retry * 2, 240)
        }
    }
}

private enum IMAPFailure: Error {
    case disconnected, malformed, unauthorized, unavailable
}

/// Exactly one reader owns the receive buffer. Network.framework serializes
/// writes and cancellation, including the independent renewal timer.
final class IMAPChannel: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "app.swiftmail.imap", qos: .utility)
    private static let crlf = Data([13, 10])
    private let connection: NWConnection
    private var buffer = Data()

    init(_ connection: NWConnection) {
        self.connection = connection
        connection.start(queue: Self.queue)
    }

    func close() { connection.cancel() }

    func write(_ line: String) async throws {
        try Task.checkCancellation()
        guard !line.utf8.contains(10), !line.utf8.contains(13) else { throw IMAPFailure.malformed }
        try await withCheckedThrowingContinuation { (resume: CheckedContinuation<Void, Error>) in
            connection.send(content: Data((line + "\r\n").utf8), completion: .contentProcessed { error in
                if let error { resume.resume(throwing: error) }
                else { resume.resume() }
            })
        }
    }

    func read() async throws -> String {
        while true {
            try Task.checkCancellation()
            if let end = buffer.range(of: Self.crlf) {
                guard let line = String(data: buffer[..<end.lowerBound], encoding: .utf8) else {
                    throw IMAPFailure.malformed
                }
                buffer.removeSubrange(..<end.upperBound)
                if line.uppercased().hasPrefix("* BYE") { throw IMAPFailure.disconnected }
                return line
            }
            guard buffer.count < 64 * 1024 else { throw IMAPFailure.malformed }
            let part: Data = try await withCheckedThrowingContinuation { resume in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, _, _, error in
                    if let data, !data.isEmpty { resume.resume(returning: data) }
                    else { resume.resume(throwing: error ?? IMAPFailure.disconnected) }
                }
            }
            buffer.append(part)
        }
    }

    func listen(email: String, token: String, renewal: Duration, hint: @escaping @Sendable () async -> Void) async throws {
        defer { close() }
        try await withTaskCancellationHandler {
            let handshake = deadline()
            defer { handshake.cancel() }
            try await openMailbox(email: email, token: token)
            handshake.cancel()
            var sequence: UInt64 = 0
            while true {
                sequence &+= 1
                let tag = "I\(sequence)"
                try await enterIdle(tag: tag, hint: hint)
                // Cover the race between the last REST pass and opening the
                // mailbox. Initial EXAMINE counts never represent individual mail.
                if sequence == 1 { await hint() }
                try await waitForChanges(tag: tag, renewal: renewal, hint: hint)
            }
        } onCancel: {
            self.close()
        }
    }

    private func deadline() -> Task<Void, Never> {
        Task {
            do { try await Task.sleep(for: .seconds(35)) } catch { return }
            if !Task.isCancelled { close() }
        }
    }

    private func openMailbox(email: String, token: String) async throws {
        guard try await read().uppercased().hasPrefix("* OK") else { throw IMAPFailure.unavailable }
        try await write("A1 CAPABILITY")
        var capabilities = Set<String>()
        while let line = try await response(tag: "A1") {
            let fields = line.uppercased().split(separator: " ")
            if fields.starts(with: ["*", "CAPABILITY"]) { capabilities.formUnion(fields.dropFirst(2).map(String.init)) }
        }
        guard capabilities.isSuperset(of: ["IDLE", "AUTH=XOAUTH2", "SASL-IR"]) else {
            throw IMAPFailure.unavailable
        }
        let sasl = "user=\(email)\u{1}auth=Bearer \(token)\u{1}\u{1}"
        try await write("A2 AUTHENTICATE XOAUTH2 \(Data(sasl.utf8).base64EncodedString())")
        var challenged = false
        while let line = try await response(tag: "A2") {
            if line.hasPrefix("+") {
                guard !challenged else { throw IMAPFailure.unauthorized }
                challenged = true
                // Gmail's XOAUTH2 error challenge requires an empty response.
                try await write("")
            }
        }
        guard !challenged else { throw IMAPFailure.unauthorized }

        try await write(#"A3 LIST "" "*""#)
        var allMail = #""[Gmail]/All Mail""#
        while let line = try await response(tag: "A3") {
            if let name = Self.allMailName(line) { allMail = name }
        }
        try await write("A4 EXAMINE \(allMail)")
        while try await response(tag: "A4") != nil {}
    }

    // Preserve Gmail's modified UTF-7 spelling. Only replay a validated single
    // mailbox argument. Gmail advertises the localized folder with special-use \All.
    private static func allMailName(_ line: String) -> String? {
        guard line.uppercased().hasPrefix("* LIST ("), let end = line.firstIndex(of: ")"),
              line.dropFirst(8).prefix(while: { $0 != ")" }).uppercased().split(separator: " ").contains("\\ALL")
        else { return nil }
        let fields = line[line.index(after: end)...].split(separator: " ", maxSplits: 1)
        guard fields.count == 2 else { return nil }
        let name = fields[1]
        guard !name.isEmpty, name.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        if name.first == "\"" {
            guard name.count >= 2, name.last == "\"" else { return nil }
            var escape = false
            for char in name.dropFirst().dropLast() {
                if escape { escape = false }
                else if char == "\\" { escape = true }
                else if char == "\"" { return nil }
            }
            return escape ? nil : String(name)
        }
        guard !name.contains(where: { " (){%*\"\\]".contains($0) }) else { return nil }
        return String(name)
    }

    /// A nil line is the matching tagged OK. Never pipeline a new command
    /// while Gmail can still interpret client input as an IDLE continuation.
    private func response(tag: String) async throws -> String? {
        let line = try await read()
        if line.hasPrefix("* ") || line.hasPrefix("+") { return line }
        let fields = line.split(separator: " ", maxSplits: 2)
        guard fields.count >= 2, fields[0] == tag else { throw IMAPFailure.malformed }
        guard fields[1].uppercased() == "OK" else {
            throw tag == "A2" ? IMAPFailure.unauthorized : IMAPFailure.unavailable
        }
        return nil
    }

    private func enterIdle(tag: String, hint: @Sendable () async -> Void) async throws {
        let timeout = deadline()
        defer { timeout.cancel() }
        try await write("\(tag) IDLE")
        while let line = try await response(tag: tag) {
            if line.hasPrefix("+") { return }
            if Self.changed(line) { await hint() }
        }
        throw IMAPFailure.unavailable
    }

    private func waitForChanges(tag: String, renewal: Duration, hint: @Sendable () async -> Void) async throws {
        let started = ContinuousClock.now
        let timer = Task {
            do {
                try await Task.sleep(for: renewal)
                try await write("DONE")
                try await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { close() }
            } catch is CancellationError {} catch { close() }
        }
        defer { timer.cancel() }
        while let line = try await response(tag: tag) {
            if Self.changed(line) { await hint() }
        }
        // Unexpected early tagged completion means the stream is unhealthy.
        guard started.duration(to: .now) >= renewal else { throw IMAPFailure.disconnected }
    }

    private static func changed(_ line: String) -> Bool {
        let parts = line.uppercased().split(separator: " ", maxSplits: 3)
        guard parts.count >= 2, parts[0] == "*" else { return false }
        if parts[1] == "VANISHED" { return true }
        guard parts.count >= 3, UInt64(parts[1]) != nil else { return false }
        return ["EXISTS", "EXPUNGE", "FETCH", "RECENT"].contains(parts[2])
    }
}
