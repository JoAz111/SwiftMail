// SPDX-License-Identifier: MIT

import AppKit

/// Decides when a committed email document's privacy mask may lift.
///
/// Revealing at navigation commit exposed the thread shell before the latest
/// message frame loaded (hidden in dark mode until its appearance policy
/// commits), so the body appeared in a second pass. The mask now lifts when
/// the latest frame reports ready (carrying its measured height), or after
/// `fallbackDelay` so a stuck frame never leaves the pane blank. Locations
/// are the documents' content-addressed entry URLs; a fresh gate is installed
/// whenever the surface is re-masked, so late reports for a previous
/// presentation can never reveal the next one.
struct EmailPresentationRevealGate: Equatable {
    enum Trigger: Equatable { case immediate, latestFrameReady, timeout }

    struct Reveal: Equatable {
        let location: String
        let trigger: Trigger
        let height: CGFloat?
    }

    enum Decision: Equatable {
        /// Keep the mask; the caller schedules `timedOut` after `fallbackDelay`.
        case wait
        case reveal(Reveal)
        case ignore
    }

    static let fallbackDelay: Duration = .milliseconds(50)

    var awaitingLocation: String?
    var lastReveal: Reveal?
    /// A ready report can beat the commit callback; remember only the latest.
    private var earlyReady: (location: String, height: CGFloat)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.awaitingLocation == rhs.awaitingLocation
            && lhs.lastReveal == rhs.lastReveal
            && lhs.earlyReady?.location == rhs.earlyReady?.location
            && lhs.earlyReady?.height == rhs.earlyReady?.height
    }

    mutating func committed(location: String, awaitsLatestFrame: Bool) -> Decision {
        guard lastReveal?.location != location, awaitingLocation != location else {
            return .ignore
        }
        if let early = earlyReady, early.location == location {
            earlyReady = nil
            return reveal(location, .latestFrameReady, height: early.height)
        }
        guard awaitsLatestFrame else { return reveal(location, .immediate, height: nil) }
        awaitingLocation = location
        return .wait
    }

    mutating func latestFrameReady(location: String, height: CGFloat) -> Decision {
        guard awaitingLocation == location else {
            if lastReveal?.location != location { earlyReady = (location, height) }
            return .ignore
        }
        return reveal(location, .latestFrameReady, height: height)
    }

    mutating func timedOut(location: String) -> Decision {
        guard awaitingLocation == location else { return .ignore }
        return reveal(location, .timeout, height: nil)
    }

    mutating func reveal(_ location: String, _ trigger: Trigger, height: CGFloat?) -> Decision {
        awaitingLocation = nil
        let reveal = Reveal(location: location, trigger: trigger, height: height)
        lastReveal = reveal
        return .reveal(reveal)
    }
}
