import Foundation

/// Decides what to do with a mouse's extra buttons (number 3 and up, e.g. the
/// two thumb buttons) so that pressing two of them together is push-to-talk
/// while a single one keeps its normal job (back / forward).
///
/// The first button's press is held back for a moment. If a second button
/// follows, both are swallowed and the chord begins; if not, the held press
/// is delivered late. The chord ends as soon as either button is released.
///
/// Pure state machine: the caller owns the timer and the real events.
struct MouseChord {
    enum Change { case none, began, ended }
    enum Replay {
        case none
        /// Deliver the held-back press now.
        case down
        /// Deliver the held-back press and this release, in that order.
        case downAndUp
    }

    struct Decision: Equatable {
        /// Let the current event through to the app under the pointer.
        var pass = false
        var replay = Replay.none
        var change = Change.none
    }

    /// How long the first press waits for the second button.
    static let window: TimeInterval = 0.12
    static let firstExtraButton = 3

    /// Extra buttons that are down; true if the app has seen the press.
    private var held: [Int: Bool] = [:]
    /// The button whose press is being held back.
    private(set) var pending: Int?
    private(set) var isActive = false

    var heldButtons: [Int] { Array(held.keys) }

    mutating func down(_ button: Int) -> Decision {
        if let seen = held[button] { return Decision(pass: seen) }
        let isFirst = held.isEmpty
        held[button] = false
        if isFirst {
            pending = button
            return Decision()
        }
        pending = nil
        guard !isActive else { return Decision() }  // a third button
        isActive = true
        return Decision(change: .began)
    }

    mutating func up(_ button: Int) -> Decision {
        guard let seen = held.removeValue(forKey: button) else { return Decision(pass: true) }
        if pending == button {
            pending = nil
            return Decision(replay: .downAndUp)
        }
        // The app only gets a release for a press it has seen.
        var decision = Decision(pass: seen)
        if isActive {
            isActive = false
            decision.change = .ended
        }
        return decision
    }

    /// The window passed without a second button.
    mutating func windowExpired() -> Decision {
        guard let button = pending else { return Decision() }
        pending = nil
        held[button] = true
        return Decision(replay: .down)
    }
}
