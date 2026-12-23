import Foundation

/// What to make of stored dates after the device's clock was wrong.
public enum ClockPolicy {
    /// Small corrections of the clock are normal; anything further ahead was written under a wrong date.
    public static let tolerance: TimeInterval = 60

    /// True when `date` lies so far ahead of `now` that it says nothing about when the value was read.
    public static func isAhead(_ date: Date, of now: Date) -> Bool {
        date.timeIntervalSince(now) > tolerance
    }

    /// Whether a value dated `new` takes the place of one dated `old`: the newer one wins, except that a date
    /// ahead of the clock always gives way to one that is not. Equal dates keep the old value.
    public static func replaces(_ new: Date, _ old: Date?, now: Date) -> Bool {
        guard let old else { return true }
        let newIsAhead = isAhead(new, of: now)
        let oldIsAhead = isAhead(old, of: now)
        return newIsAhead == oldIsAhead ? new > old : oldIsAhead
    }
}
