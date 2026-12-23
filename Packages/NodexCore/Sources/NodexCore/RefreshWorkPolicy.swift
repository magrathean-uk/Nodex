import Foundation

/// Keeps routine refreshes from redoing work whose inputs did not change (issue #63).

/// Says whether a value differs from the one last published, so unchanged catalogues are not written again.
public struct PublishGate<Value: Equatable> {
    private var last: Value?
    public private(set) var publishCount = 0

    public init() {}

    /// True once for each distinct value. Records the value as published.
    public mutating func shouldPublish(_ value: Value) -> Bool {
        guard last != value else { return false }
        last = value
        publishCount += 1
        return true
    }

    /// Forget the last value, so the next one is published (for example after the store was cleared).
    public mutating func reset() { last = nil }
}

/// Remembers one derived result per input. Reading with an equal input returns the stored result.
public final class InputMemo<Input: Equatable, Output> {
    private var input: Input?
    private var output: Output?
    public private(set) var computeCount = 0

    public init() {}

    public func value(for newInput: Input, compute: (Input) -> Output) -> Output {
        if let input, let output, input == newInput { return output }
        let result = compute(newInput)
        input = newInput
        output = result
        computeCount += 1
        return result
    }
}

/// The metadata that decides interface order. Rates are deliberately not part of it.
public struct InterfaceOrderKey: Equatable, Sendable {
    public var name: String
    public var isDefaultRoute: Bool

    public init(name: String, isDefaultRoute: Bool) {
        self.name = name
        self.isDefaultRoute = isDefaultRoute
    }
}

public enum InterfaceOrderPolicy {
    /// Names with the default route first, otherwise in the order given.
    public static func orderedNames(_ keys: [InterfaceOrderKey]) -> [String] {
        keys.filter(\.isDefaultRoute).map(\.name) + keys.filter { !$0.isDefaultRoute }.map(\.name)
    }
}

/// Filtered rows and counts for the services list, produced in one pass over the listing.
public struct ServiceListDerivation<Item> {
    public var rows: [Item]
    public var total: Int
    public var running: Int
    public var failed: Int
}

public enum ServiceListFilter: Equatable, Sendable { case all, running, failed }

public enum ServiceListPolicy {
    /// A search covers every item, whatever the filter: someone who looks up a stopped service must not read
    /// that it does not exist.
    public static func derive<Item>(
        _ items: [Item], filter: ServiceListFilter, search: String,
        isRunning: (Item) -> Bool, isFailed: (Item) -> Bool, matches: (Item, String) -> Bool
    ) -> ServiceListDerivation<Item> {
        var rows: [Item] = []
        var running = 0
        var failed = 0
        for item in items {
            let itemRunning = isRunning(item)
            let itemFailed = isFailed(item)
            if itemRunning { running += 1 }
            if itemFailed { failed += 1 }
            let isShown: Bool
            if search.isEmpty {
                switch filter {
                case .all: isShown = true
                case .running: isShown = itemRunning
                case .failed: isShown = itemFailed
                }
            } else {
                isShown = matches(item, search)
            }
            if isShown { rows.append(item) }
        }
        return ServiceListDerivation(rows: rows, total: items.count, running: running, failed: failed)
    }
}
