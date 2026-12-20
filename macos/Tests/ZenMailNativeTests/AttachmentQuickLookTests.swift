// SPDX-License-Identifier: MIT

import Foundation
import Testing
@testable import ZenMailNative

@Suite("Attachment Quick Look")
struct AttachmentQuickLookTests {
    @Test("A downloaded file becomes a Quick Look request")
    func downloadedFileCreatesRequest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("invoice.pdf")
        try Data("preview".utf8).write(to: file)
        let id = UUID()

        let request = try #require(AttachmentQuickLookRequest(path: file.path, id: id))

        #expect(request.id == id)
        #expect(request.url == file.standardizedFileURL)
    }

    @Test("A missing file cannot open an empty Quick Look panel")
    func missingFileIsRejected() {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .path

        #expect(AttachmentQuickLookRequest(path: path) == nil)
    }

    @Test("The same attachment can be presented more than once")
    func repeatedFileCreatesDistinctRequests() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("statement.pdf")
        try Data("preview".utf8).write(to: file)

        let first = try #require(AttachmentQuickLookRequest(path: file.path))
        let second = try #require(AttachmentQuickLookRequest(path: file.path))

        #expect(first.url == second.url)
        #expect(first.id != second.id)
    }
}
