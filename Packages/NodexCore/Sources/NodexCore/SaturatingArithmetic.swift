import Foundation

/// Arithmetic for numbers a server reports. Swift traps on overflow, so an absurd value must stop at the
/// limit instead of ending the app.
public enum SaturatingArithmetic {
    public static func add(_ a: Int64, _ b: Int64) -> Int64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        guard overflow else { return sum }
        return a < 0 ? .min : .max
    }

    public static func multiply(_ a: Int64, _ b: Int64) -> Int64 {
        let (product, overflow) = a.multipliedReportingOverflow(by: b)
        guard overflow else { return product }
        return (a < 0) == (b < 0) ? .max : .min
    }

    /// Truncates like `Int64(_:)`, but stops at the limits; NaN is 0.
    public static func int64(_ value: Double) -> Int64 {
        guard !value.isNaN else { return 0 }
        // Double(Int64.max) rounds up to 2^63, which no longer fits.
        if value >= Double(Int64.max) { return .max }
        if value <= Double(Int64.min) { return .min }
        return Int64(value)
    }
}
