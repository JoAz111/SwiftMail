// SPDX-License-Identifier: MIT

import AppKit
import QuickLookUI
import SwiftUI

/// A one-shot Quick Look request. Identity is intentionally separate from the
/// URL so closing and reopening the same attachment presents it again.
struct AttachmentQuickLookRequest: Equatable {
    let id: UUID
    let url: URL

    init?(
        path: String,
        id: UUID = UUID()
    ) {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue
        else { return nil }
        self.id = id
        self.url = url
    }
}

/// Bridges SwiftUI attachment state into Quick Look's AppKit responder chain.
struct AttachmentQuickLookHost: NSViewRepresentable {
    let request: AttachmentQuickLookRequest?

    func makeNSView(context: Context) -> AttachmentQuickLookResponderView {
        AttachmentQuickLookResponderView()
    }

    func updateNSView(_ view: AttachmentQuickLookResponderView, context: Context) {
        view.update(request: request)
    }

    static func dismantleNSView(
        _ view: AttachmentQuickLookResponderView,
        coordinator: Void
    ) {
        view.dismantle()
    }
}

final class AttachmentQuickLookResponderView: NSView, QLPreviewPanelDataSource {
    private var request: AttachmentQuickLookRequest?
    private weak var sourceWindow: NSWindow?
    private weak var previousFirstResponder: NSResponder?

    override var acceptsFirstResponder: Bool { true }

    func update(request: AttachmentQuickLookRequest?) {
        guard self.request?.id != request?.id else { return }
        self.request = request
        guard request != nil else { return }
        present()
    }

    func dismantle() {
        guard QLPreviewPanel.sharedPreviewPanelExists(),
              let panel = QLPreviewPanel.shared()
        else { return }
        if panel.dataSource === self {
            panel.orderOut(nil)
            panel.dataSource = nil
        }
        restoreFirstResponder()
        request = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
        request != nil
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        if panel.dataSource === self {
            panel.dataSource = nil
        }
        restoreFirstResponder()
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        request == nil ? 0 : 1
    }

    func previewPanel(
        _ panel: QLPreviewPanel!,
        previewItemAt index: Int
    ) -> (any QLPreviewItem)! {
        guard index == 0, let request else { return nil }
        return request.url as NSURL
    }

    private func present() {
        guard let window else { return }
        sourceWindow = window
        if window.firstResponder !== self {
            previousFirstResponder = window.firstResponder
            guard window.makeFirstResponder(self) else { return }
        }
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.updateController()
        panel.currentPreviewItemIndex = 0
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    private func restoreFirstResponder() {
        if let sourceWindow, sourceWindow.firstResponder === self {
            sourceWindow.makeFirstResponder(previousFirstResponder)
        }
        previousFirstResponder = nil
        sourceWindow = nil
    }
}
