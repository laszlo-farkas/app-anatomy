import Foundation

/// A pending preview belongs to exactly one selection. A superseded or
/// dismissed request must not publish its report or clear a newer selection.
struct QuickLookRequestEpoch {
    private var current: UUID?

    mutating func begin() -> UUID {
        let id = UUID()
        current = id
        return id
    }

    mutating func invalidate() {
        current = nil
    }

    /// The current request is consumed once, on either success or failure.
    mutating func finish(_ id: UUID) -> Bool {
        guard current == id else { return false }
        current = nil
        return true
    }
}
