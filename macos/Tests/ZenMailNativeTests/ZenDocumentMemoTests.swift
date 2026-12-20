// SPDX-License-Identifier: MIT
//
// This file contains executable tests for the Zen Mode card document memo.
// Zen used to rebuild its HTML document inside `body`, so every height
// measurement, counter pulse, or thread-count change re-ran the renderer on the
// main actor. The document must be built once per (thread, html, appearance).

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Zen document memo")
struct ZenDocumentMemoTests {
    private let key = ZenDocumentKey(
        threadID: "thread-1",
        bodyHTML: "<p>Hello</p>",
        remoteImages: true,
        darkMode: false
    )

    @Test func unchangedInputsDoNotRebuild() async {
        let rendered = await ZenRenderedDocument.render(key)
        // Height, pulse, and counter changes re-evaluate body with the same key.
        #expect(!ZenRenderedDocument.needsRender(rendered, for: key))
        #expect(!ZenRenderedDocument.needsRender(rendered, for: ZenDocumentKey(
            threadID: "thread-1", bodyHTML: "<p>Hello</p>", remoteImages: true, darkMode: false
        )))
    }

    @Test func threadHTMLAndAppearanceEachInvalidate() async {
        let rendered = await ZenRenderedDocument.render(key)
        #expect(ZenRenderedDocument.needsRender(rendered, for: ZenDocumentKey(
            threadID: "thread-2", bodyHTML: key.bodyHTML, remoteImages: true, darkMode: false
        )))
        #expect(ZenRenderedDocument.needsRender(rendered, for: ZenDocumentKey(
            threadID: key.threadID, bodyHTML: "<p>Full body</p>", remoteImages: true, darkMode: false
        )))
        #expect(ZenRenderedDocument.needsRender(rendered, for: ZenDocumentKey(
            threadID: key.threadID, bodyHTML: key.bodyHTML, remoteImages: true, darkMode: true
        )))
        #expect(ZenRenderedDocument.needsRender(rendered, for: ZenDocumentKey(
            threadID: key.threadID, bodyHTML: key.bodyHTML, remoteImages: false, darkMode: false
        )))
        #expect(ZenRenderedDocument.needsRender(nil, for: key))
    }

    @Test func offMainRenderMatchesTheSynchronousDocument() async {
        let rendered = await ZenRenderedDocument.render(key)
        #expect(rendered.key == key)
        #expect(rendered.document == EmailHTMLDocument.makeRendered(
            bodyHTML: key.bodyHTML,
            remoteImages: key.remoteImages,
            darkMode: key.darkMode
        ))
    }

    /// A previous thread's body stays mounted (keeping the pooled web view)
    /// but is only shown for the thread it belongs to; a same-thread upgrade
    /// from preview to full body keeps showing the preview until it lands.
    @Test func staleDocumentIsOnlyPresentableForItsOwnThread() async {
        let rendered = await ZenRenderedDocument.render(key)
        #expect(rendered.isPresentable(for: "thread-1"))
        #expect(!rendered.isPresentable(for: "thread-2"))
    }
}
