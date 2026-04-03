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

    private nonisolated let shouldStop = OSAllocatedUnfairLock(initialState: false)

    /// Begin a background-extending activity. The `onExpiration` closure is called
    /// on the main actor when the OS signals time is nearly up.
    func begin(
        named name: String = "Nodex SSH Grace",
        onExpiration: @escaping @MainActor @Sendable () -> Void
    ) {
        end()
        shouldStop.withLock { $0 = false }
        let stopLock = shouldStop
        // Use GCD instead of Task.detached to avoid blocking a cooperative thread.
        // performExpiringActivity is blocking by design — it must hold its thread.
        DispatchQueue.global(qos: .utility).async {
            Foundation.ProcessInfo.processInfo.performExpiringActivity(withReason: name) { expiring in
                if expiring {
                    Task { @MainActor in onExpiration() }
                    return
                }
                while !stopLock.withLock({ $0 }) {
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
        }
    }

    /// Signal the background activity to stop.
    func end() {
        shouldStop.withLock { $0 = true }
    }
}
