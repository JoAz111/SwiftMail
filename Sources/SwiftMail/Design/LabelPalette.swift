// SPDX-License-Identifier: MIT

import AppKit
import SwiftUI

/// A varied, legible subset of colors SwiftMail offers for Gmail user labels.
///
/// Gmail rejects arbitrary label colors. Every value here is from Gmail's
/// documented allowlist, so a choice made in SwiftMail remains valid in Gmail.
struct LabelPastel: Identifiable, Equatable, Sendable {
    let name: String
    let backgroundHex: String
    let textHex: String

    var id: String { backgroundHex }

    static let choices: [LabelPastel] = [
        LabelPastel(name: "Rose", backgroundHex: "#e66550", textHex: "#000000"),
        LabelPastel(name: "Apricot", backgroundHex: "#eaa041", textHex: "#000000"),
        LabelPastel(name: "Butter", backgroundHex: "#d5ae49", textHex: "#000000"),
        LabelPastel(name: "Sage", backgroundHex: "#44b984", textHex: "#000000"),
        LabelPastel(name: "Aqua", backgroundHex: "#2da2bb", textHex: "#000000"),
        LabelPastel(name: "Ocean", backgroundHex: "#3c78d8", textHex: "#000000"),
        LabelPastel(name: "Violet", backgroundHex: "#8e63ce", textHex: "#000000"),
        LabelPastel(name: "Berry", backgroundHex: "#e07798", textHex: "#000000"),
        LabelPastel(name: "Graphite", backgroundHex: "#999999", textHex: "#000000"),
        LabelPastel(name: "Scarlet", backgroundHex: "#cc3a21", textHex: "#000000"),
        LabelPastel(name: "Tangerine", backgroundHex: "#ffbc6b", textHex: "#000000"),
        LabelPastel(name: "Gold", backgroundHex: "#f2c960", textHex: "#000000"),
        LabelPastel(name: "Forest", backgroundHex: "#0b804b", textHex: "#000000"),
        LabelPastel(name: "Ice", backgroundHex: "#98d7e4", textHex: "#000000"),
        LabelPastel(name: "Navy", backgroundHex: "#285bac", textHex: "#000000"),
        LabelPastel(name: "Lavender", backgroundHex: "#b694e8", textHex: "#000000"),
        LabelPastel(name: "Mulberry", backgroundHex: "#b65775", textHex: "#000000"),
        LabelPastel(name: "Silver", backgroundHex: "#c2c2c2", textHex: "#000000"),
        LabelPastel(name: "Coral", backgroundHex: "#f2b2a8", textHex: "#000000"),
        LabelPastel(name: "Peach", backgroundHex: "#ffc8af", textHex: "#000000"),
        LabelPastel(name: "Lemon", backgroundHex: "#fbe983", textHex: "#000000"),
        LabelPastel(name: "Mint", backgroundHex: "#3dc789", textHex: "#000000"),
        LabelPastel(name: "Sky", backgroundHex: "#6d9eeb", textHex: "#000000"),
        LabelPastel(name: "Plum", backgroundHex: "#653e9b", textHex: "#000000"),
        LabelPastel(name: "Blush", backgroundHex: "#f7a7c0", textHex: "#000000"),
        LabelPastel(name: "Petal", backgroundHex: "#fbd3e0", textHex: "#000000"),
        LabelPastel(name: "Seafoam", backgroundHex: "#68dfa9", textHex: "#000000"),
        LabelPastel(name: "Dew", backgroundHex: "#b3efd3", textHex: "#000000"),
        LabelPastel(name: "Powder", backgroundHex: "#b6cff5", textHex: "#000000"),
        LabelPastel(name: "Lilac", backgroundHex: "#e3d7ff", textHex: "#000000"),
    ]

    static let fallback = LabelPastel(
        name: "Graphite",
        backgroundHex: "#999999",
        textHex: "#000000"
    )

    static func matching(_ hex: String?, seed: String = "") -> LabelPastel {
        let resolvedHex = LabelColorPresentation.resolvedSourceHex(for: hex, seed: seed)
        return choices.first {
            $0.backgroundHex.caseInsensitiveCompare(resolvedHex) == .orderedSame
        } ?? fallback
    }

    static func leastUsed(in labels: [GmailLabel]) -> LabelPastel {
        guard let first = choices.first else { return fallback }
        let usage = labels.reduce(into: [String: Int]()) { counts, label in
            let hex = LabelColorPresentation.resolvedSourceHex(
                for: label.colorHex,
                seed: label.name
            ).lowercased()
            counts[hex, default: 0] += 1
        }
        return choices.min {
            usage[$0.backgroundHex.lowercased(), default: 0]
                < usage[$1.backgroundHex.lowercased(), default: 0]
        } ?? first
    }
}

enum LabelColorPresentation {
    struct Colors {
        let background: Color
        let foreground: Color
    }

    static func colors(
        for hex: String?,
        seed: String,
        colorScheme: ColorScheme
    ) -> Colors {
        let dark = colorScheme == .dark
        let sourceHex = resolvedSourceHex(for: hex, seed: seed)
        guard let base = rgb(sourceHex) else { return Colors(background: .gray, foreground: .black) }

        let source = NSColor(
            srgbRed: base.red,
            green: base.green,
            blue: base.blue,
            alpha: 1
        )
        var hue: CGFloat = 0
        var sourceSaturation: CGFloat = 0
        var sourceBrightness: CGFloat = 0
        var alpha: CGFloat = 0
        source.getHue(
            &hue,
            saturation: &sourceSaturation,
            brightness: &sourceBrightness,
            alpha: &alpha
        )
        let neutral = sourceSaturation < 0.08
        let displayBrightness: CGFloat = dark
            ? 0.78 + (sourceBrightness * 0.16)
            : 0.58 + (sourceBrightness * 0.22)
        let displayColor = NSColor(
            calibratedHue: hue,
            saturation: neutral
                ? 0
                : min(max(sourceSaturation, dark ? 0.44 : 0.52), dark ? 0.58 : 0.68),
            brightness: displayBrightness,
            alpha: 1
        ).usingColorSpace(.sRGB) ?? source
        return Colors(background: Color(nsColor: displayColor), foreground: ink(on: displayColor))
    }

    static func ink(on displayColor: NSColor) -> Color {
        // Compare black and white against the actual rendered chip in linear sRGB.
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(displayColor.redComponent)
            + 0.7152 * linear(displayColor.greenComponent)
            + 0.0722 * linear(displayColor.blueComponent)
        let blackContrast = (luminance + 0.05) / 0.05
        let whiteContrast = 1.05 / (luminance + 0.05)
        return blackContrast >= whiteContrast ? .black : .white
    }

    static func resolvedSourceHex(for hex: String?, seed: String) -> String {
        if let hex, rgb(hex) != nil {
            return hex
        }
        guard !LabelPastel.choices.isEmpty else {
            return LabelPastel.fallback.backgroundHex
        }
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in seed.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return LabelPastel.choices[Int(hash % UInt64(LabelPastel.choices.count))].backgroundHex
    }

    private static func rgb(_ hex: String?) -> (red: Double, green: Double, blue: Double)? {
        guard let hex else { return nil }
        let digits = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard digits.count == 6, let value = UInt(digits, radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF) / 255,
            Double((value >> 8) & 0xFF) / 255,
            Double(value & 0xFF) / 255
        )
    }
}
