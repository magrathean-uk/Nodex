// Fuzz-only shim. NOT part of the app.
//
// Parsers.swift does `import os` for `Logger.ssh.debug(...)`. Apple's os module is absent on Linux; this stand-in
// provides a no-op Logger so the unchanged product file compiles. Messages are never evaluated.
public struct Logger: Sendable {
    public init() {}
    public init(subsystem: String, category: String) {}
    public func debug(_ message: @autoclosure () -> String) {}
    public func info(_ message: @autoclosure () -> String) {}
    public func notice(_ message: @autoclosure () -> String) {}
    public func warning(_ message: @autoclosure () -> String) {}
    public func error(_ message: @autoclosure () -> String) {}
    public func fault(_ message: @autoclosure () -> String) {}
}
