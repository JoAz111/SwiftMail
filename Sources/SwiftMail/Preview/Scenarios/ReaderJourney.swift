// SPDX-License-Identifier: MIT

#if SWIFTMAIL_GOLDENS && DEBUG
import AppKit
import Foundation
import WebKit
import SwiftUI

extension OffscreenGoldens {
    static func soak(store: MailStore, table: NSTableView, owner: MailboxTable.Coordinator,
                             model: () -> MailboxTable, account: Account) async throws {
        var elapsed = [Double]()
        let clock = ContinuousClock()
        let ids = Array(model().rows.ids.prefix(5))
        guard ids.count == 5 else { throw Failure("Missing soak fixtures") }
        for i in 0..<200 {
            let offset = i % ids.count
            owner.apply(model())
            guard let row = table.view(atColumn: 0, row: offset + 1, makeIfNecessary: true) else {
                throw Failure("Mailbox row disappeared during soak")
            }
            let start = clock.now
            let limit = start.advanced(by: .seconds(5))
            guard row.accessibilityPerformPress(), store.openedThreadID == ids[offset] else {
                throw Failure("Unexpected selection during soak")
            }
            while store.openedMessages.isEmpty && clock.now < limit { try await Task.sleep(for: .milliseconds(1)) }
            guard !store.openedMessages.isEmpty else { throw Failure("Message load timed out") }
            let revision = store.openedDocumentRevision
            let meta = ReadingPaneRenderMetadata.make(
                threadID: ids[offset], revision: revision, accountID: account.id, messages: store.openedMessages,
                fallbackHTML: "", attachmentsByMessageID: Dictionary(uniqueKeysWithValues: store.openedMessages.map {
                    ($0.id, store.attachments(forMessage: $0.id))
                })
            )
            let input = meta.documentRenderInput(remoteImages: false, darkMode: false, currentUserEmail: account.email)
            let document = await EmailDocumentRenderCache.shared.document(
                for: input, assetKey: meta.documentAssetKey(remoteImages: false, darkMode: false)
            )
            let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: ids[offset])
            let coordinator = body.makeCoordinator()
            let web = body.makeWebView(coordinator: coordinator)
            defer { EmailBodyWebView.dismantleNSView(web, coordinator: coordinator) }
            web.setFrameSize(NSSize(width: 900, height: 640))
            while !WebKitWarmer.shared.isReadable(document, surface: .reading), clock.now < limit {
                try await Task.sleep(for: .milliseconds(1))
            }
            guard web.url == document.entryURL, WebKitWarmer.shared.isReadable(document, surface: .reading),
                  store.openedThreadID == ids[offset], revision == store.openedDocumentRevision else {
                throw Failure("Unconfirmed document at open \(i + 1)")
            }
            let duration = start.duration(to: clock.now).components
            elapsed.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            store.presentedMessage(accountID: account.id, threadID: ids[offset], revision: revision)
            store.closeThread()
            if (i + 1).isMultiple(of: 25) {
                let mb = MailBenchRunner.residentMegabytes()
                print(String(format: "After %d opens, runner footprint %.1f MiB (excludes WebKit helpers)", i + 1, mb))
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        let warm = elapsed.dropFirst(ids.count).sorted()
        print(String(format: "After five opens, %d warm opens, p50 %.1f ms, p95 %.1f ms, max %.1f ms",
                     warm.count, warm[warm.count / 2], warm[Int(ceil(Double(warm.count) * 0.95)) - 1], warm.last ?? 0))
    }

    /// Capture the actual sample message pixels. Never promote snapshots to references here.
    static func captureReader(store: MailStore, threadID: String, account: Account, output: URL) async throws {
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID, revision: store.openedDocumentRevision, accountID: account.id,
            messages: store.openedMessages, fallbackHTML: "", attachmentsByMessageID:
                Dictionary(uniqueKeysWithValues: store.openedMessages.map { ($0.id, store.attachments(forMessage: $0.id)) })
        )
        // A hidden WebKit view can defer animation frames when resizing an already
        // loaded document. Mount a distinct document at each viewport size.
        for (width, dark) in [(900, false), (480, true), (480, false)] {
            // Exercise the reader default and its opt-out with the same self-contained mail.
            let input = metadata.documentRenderInput(
                remoteImages: width == 900 && AppUI().loadRemoteImages, darkMode: dark, currentUserEmail: account.email
            )
            let document = await EmailDocumentRenderCache.shared.document(for: input)
            let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: threadID)
            let owner = body.makeCoordinator()
            WebKitWarmer.shared.webView(for: .reading).setFrameSize(NSSize(width: width, height: 900))
            let web = body.makeWebView(coordinator: owner)
            defer { EmailBodyWebView.dismantleNSView(web, coordinator: owner) }
            for _ in 0..<250 {
                if WebKitWarmer.shared.isReadable(document, surface: .reading) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard WebKitWarmer.shared.isReadable(document, surface: .reading), web.url == document.entryURL,
                  store.openedThreadID == threadID else { throw Failure("Wrong document for \(threadID)") }
            // The ready signal precedes layout updates caused by a narrower reader.
            let height = try await settledHeight(of: web, width: width)
            web.setFrameSize(NSSize(width: width, height: height))
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = true
            let image = try await web.takeSnapshot(configuration: config)
            let file = output.appendingPathComponent("\(threadID)-\(width)-\(dark ? "dark" : "light").png")
            guard let data = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: data),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure("No reader PNG") }
            try png.write(to: file, options: .atomic)
            print("Captured \(file.lastPathComponent), \(height) pt")
            if threadID == "html-quote-chain", width == 900 {
                let toggle = """
                    document.querySelector('.sm-msg-latest iframe').contentDocument.querySelector('.sm-quoted-history-toggle').click()
                    """
                _ = try await web.evaluateJavaScript(toggle)
                let expanded = try await settledHeight(of: web, width: width)
                _ = try await web.evaluateJavaScript(toggle)
                let restored = try await settledHeight(of: web, width: width)
                guard expanded > height, abs(restored - height) <= 2 else {
                    throw Failure("Quote did not resize from \(height) to \(expanded) and back (\(restored))")
                }
                print("Quoted history in WebKit grew and returned to its original height")
            }
        }
    }

    static func compareReader(in output: URL, references: URL) throws {
        let samples = ["html-newsletter-480-light", "html-receipt-480-dark", "html-dashboard-900-light",
                       "html-international-480-dark", "html-quote-chain-900-light", "html-layout-stress-480-light"]
        for sample in samples {
            let name = sample + ".png"
            let actual = try Data(contentsOf: output.appendingPathComponent(name))
            let baseline = try Data(contentsOf: references.appendingPathComponent(name))
            guard actual == baseline else { throw Failure("Reader mismatch in \(name)") }
        }
        print("All six WebKit reader goldens match.")
    }

    private static func settledHeight(of web: WKWebView, width: Int) async throws -> Int {
        var previous = 0
        var stable = 0
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(40))
            let size: Any = try await withCheckedThrowingContinuation { continuation in
                web.callAsyncJavaScript("""
                    await document.fonts.ready;
                    if (innerWidth !== width) return 0;
                    const frame = document.querySelector('.sm-msg-latest iframe[src]');
                    const body = frame?.contentDocument?.body;
                    if (!body || !body.innerText.trim()) return 0;
                    await frame.contentDocument.fonts.ready;
                    if (Math.abs(Math.max(72, body.scrollHeight, body.offsetHeight) - frame.clientHeight) > 2) return 0;
                    const images = body.querySelectorAll('img[src^="data:image/"]');
                    if (Array.from(images).some(image => !image.complete || image.naturalWidth === 0)) return 0;
                    return Math.ceil(document.body.getBoundingClientRect().height);
                    """, arguments: ["width": width], in: nil, in: .defaultClient) { continuation.resume(with: $0) }
            }
            guard let height = (size as? NSNumber)?.intValue, (1...3600).contains(height) else {
                stable = 0
                continue
            }
            stable = height == previous ? stable + 1 : 0
            if stable >= 3 { return height }
            previous = height
        }
        throw Failure("Unstable sample message layout at \(width) pt")
    }

    static func readNewsletter(
        store: MailStore, threadID: String, account: Account, interruptWith other: MailThread? = nil
    ) async throws {
        guard store.openedThread?.isUnread == true else { throw Failure("Marked read before WebKit") }
        let revision = store.openedDocumentRevision
        let metadata = ReadingPaneRenderMetadata.make(
            threadID: threadID, revision: revision, accountID: account.id, messages: store.openedMessages,
            fallbackHTML: "", attachmentsByMessageID: Dictionary(uniqueKeysWithValues: store.openedMessages.map {
                ($0.id, store.attachments(forMessage: $0.id))
            })
        )
        let input = metadata.documentRenderInput(remoteImages: false, darkMode: false, currentUserEmail: account.email)
        let document = await EmailDocumentRenderCache.shared.document(for: input)
        let body = EmailBodyWebView(document: document, contentHeight: .constant(120), presentationID: threadID, onPresented: {
            store.presentedMessage(accountID: account.id, threadID: threadID, revision: revision)
        })
        let owner = body.makeCoordinator()
        let web = body.makeWebView(coordinator: owner)
        defer { EmailBodyWebView.dismantleNSView(web, coordinator: owner) }
        web.setFrameSize(NSSize(width: 900, height: 640))
        if let other {
            store.open(other)
            for _ in 0..<250 {
                if WebKitWarmer.shared.isReadable(document, surface: .reading) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            await Task.yield()
            guard WebKitWarmer.shared.isReadable(document, surface: .reading),
                  store.openedThread?.id == other.id, store.openedThread?.isUnread == true,
                  store.threads.first(where: { $0.id == threadID })?.isUnread == true else {
                throw Failure("Late newsletter presentation affected the active conversation")
            }
            print("Switching to the receipt before WebKit finishes keeps both conversations unread")
            return
        }
        for _ in 0..<250 {
            if store.openedThread?.isUnread == false { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard store.openedThread?.isUnread == false, web.url == document.entryURL,
              WebKitWarmer.shared.isReadable(document, surface: .reading) else {
            throw Failure("No confirmed sample presentation. Revision \(revision) → \(store.openedDocumentRevision), " +
                          "matching URL \(web.url == document.entryURL), ready \(WebKitWarmer.shared.isReadable(document, surface: .reading))")
        }
        print("Unread until WebKit confirmed the newsletter body")
    }
}
#endif
