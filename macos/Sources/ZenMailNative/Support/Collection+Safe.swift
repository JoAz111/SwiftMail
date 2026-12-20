// SPDX-License-Identifier: MIT

// Adds a bounds-checked lookup shared by presentation code that consumes optional
// positions. It does not alter collection indexing semantics or catch invalid indices
// that cannot be compared against the collection's own `indices`.

/// Adds optional element lookup to every Swift collection.
///
/// This prevents UI code from trapping when selection indices briefly outlive a
/// collection update, while leaving ordinary subscript behavior unchanged.

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
