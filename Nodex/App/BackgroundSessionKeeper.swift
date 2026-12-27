//
//  BackgroundSessionKeeper.swift
//  Nodex
//
//  Manages background task lifetime using Foundation's performExpiringActivity.
//  Zero UIKit dependency.
//

import Foundation
import os

@MainActor
final class BackgroundSessionKeeper {
    static let shared = BackgroundSessionKeeper()

    /// One grace period. Its worker and its expiration can both come late, after the next period began, so each
    /// carries the period it was started for: it can neither outlive its own nor end another one.
    private nonisolated final class Period: Sendable {
        private let stopped = OSAllocatedUnfairLock(initialState: false)
        var isStopped: Bool { stopped.withLock { $0 } }
        func stop() { stopped.withLock { $0 = true } }
    }

    private var current: Period?

    /// Begin a background-extending activity. The `onExpiration` closure is called at most once, on the main
    /// actor, when the OS signals time is nearly up and this activity is still the current one. What it does
    /// must happen in the closure itself: a further hop could end the next activity.
    func begin(
        named name: String = "Nodex SSH Grace",
        onExpiration: @escaping @MainActor @Sendable () -> Void
    ) {
        end()
        let period = Period()
        current = period
        // Use GCD instead of Task.detached to avoid blocking a cooperative thread.
        // performExpiringActivity is blocking by design — it must hold its thread.
        DispatchQueue.global(qos: .utility).async {
            Foundation.ProcessInfo.processInfo.performExpiringActivity(withReason: name) { expiring in
                if expiring {
                    Task { @MainActor in self.expire(period, onExpiration) }
                    return
                }
                while !period.isStopped {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    /// Signal the background activity to stop.
    func end() {
        current?.stop()
        current = nil
    }

    private func expire(_ period: Period, _ onExpiration: @MainActor () -> Void) {
        guard current === period else { return }
        onExpiration()
        period.stop()
        if current === period { current = nil }
    }
}
