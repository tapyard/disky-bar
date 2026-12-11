import Foundation

/// The status items' click policy (ported from the reference app). A popover can be dismissed on the
/// mouse-down of a repeat click and the button's mouse-up action then fires: a show request that
/// arrives just after a close is that same click, not a second one.
public enum StatusItemToggle {
    public enum Decision: Equatable, Sendable { case show, close, ignore }

    public static let closeRecency: TimeInterval = 0.25

    /// `isShown`: the popover is open **on the clicked item**.
    public static func decide(isShown: Bool, lastClosedAt: Date?, now: Date) -> Decision {
        if isShown { return .close }
        if let lastClosedAt, now.timeIntervalSince(lastClosedAt) < closeRecency { return .ignore }
        return .show
    }
}
