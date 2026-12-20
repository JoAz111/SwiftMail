// SPDX-License-Identifier: MIT

import Foundation
import SwiftParser
import SwiftSyntax

// Count physical lines, including attributes and blank lines inside functions.
// Visit all conditional branches, including debug-only offscreen journeys.
final class Limits: SyntaxAnyVisitor {
    let file: String
    let locations: SourceLocationConverter
    var violations = 0

    init(file: String, tree: SourceFileSyntax) {
        self.file = file
        locations = SourceLocationConverter(fileName: file, tree: tree)
        super.init(viewMode: .sourceAccurate)
    }

    override func visitAny(_ node: Syntax) -> SyntaxVisitorContinueKind {
        switch node.kind {
        case .functionDecl, .initializerDecl, .deinitializerDecl, .subscriptDecl:
            let start = locations.location(for: node.positionAfterSkippingLeadingTrivia).line
            let end = locations.location(for: node.endPositionBeforeTrailingTrivia).line
            if end - start + 1 > 70 {
                print("\(file):\(start): \(end - start + 1) lines in declaration (limit 70)")
                violations += 1
            }
        default: break
        }
        return .visitChildren
    }
}

let root = "Sources/ZenMailNative"
let files = try FileManager.default.subpathsOfDirectory(atPath: root).filter { $0.hasSuffix(".swift") }
guard !files.isEmpty else { exit(1) }
var violations = 0
for path in files.sorted() {
    let file = "\(root)/\(path)"
    let source = try String(contentsOfFile: file, encoding: .utf8)
    let tree = Parser.parse(source: source)
    let limits = Limits(file: file, tree: tree)
    let lines = limits.locations.location(for: tree.endPosition).line - (source.hasSuffix("\n") ? 1 : 0)
    if lines > 400 {
        print("\(file): \(lines) lines in file (limit 400)")
        violations += 1
    }
    limits.walk(tree)
    violations += limits.violations
}
print("Checked \(files.count) Swift files. \(violations) size violations.")
if violations > 0 { exit(1) }
