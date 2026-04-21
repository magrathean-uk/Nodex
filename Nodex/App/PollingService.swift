//
//  PollingService.swift
//  Nodex
//
//  Owns poll delta-state and timing, extracted from AppViewModel.
//

import Combine
import Foundation
import SwiftData
import SwiftUI
import os

private let logger = Logger.polling

enum PollingFreshnessState: Equatable {
    case unknown
    case fresh
    case stale
}

enum PollingLifecyclePolicy {
    static func jitteredInterval(
        base: TimeInterval,
        jitterFraction: TimeInterval = 0.2
    ) -> TimeInterval {
        jitteredInterval(
            base: base,
            jitterFraction: jitterFraction,
            randomFactor: Double.random(in: -1...1)
        )
    }

    static func jitteredInterval(
        base: TimeInterval,
        jitterFraction: TimeInterval,
        randomFactor: TimeInterval
    ) -> TimeInterval {
        let clampedBase = max(0, base)
        let clampedJitter = max(0, min(jitterFraction, 1))
        let clampedRandom = max(-1, min(randomFactor, 1))
        return clampedBase + (clampedBase * clampedJitter * clampedRandom)
    }

    static func freshnessWindow(forPollInterval pollInterval: TimeInterval) -> TimeInterval {
        max(30, max(0, pollInterval) * 3)
    }

    static func freshnessState(
        lastUpdated: Date?,
        now: Date = .now,
        pollInterval: TimeInterval
    ) -> PollingFreshnessState {
        guard let lastUpdated else { return .unknown }
        let age = now.timeIntervalSince(lastUpdated)
        return age >= freshnessWindow(forPollInterval: pollInterval) ? .stale : .fresh
    }
}

@MainActor
final class PollingService {
    
    // Delta state for computing rates between polls
    var previousCPUSummary: CPUSummary?
    var previousNetDevRaw: String?
    var previousDiskstatsRaw: String?
    
    // Timing
    var lastSlowPollDate: Date?
    var lastPublicIPUpdated: Date?
    
    func shouldRunSlowPoll(now: Date = .now) -> Bool {
        guard let last = lastSlowPollDate else { return true }
        return now.timeIntervalSince(last) >= 60
    }
    
    func reset() {
        previousCPUSummary = nil
        previousNetDevRaw = nil
        previousDiskstatsRaw = nil
        lastSlowPollDate = nil
        lastPublicIPUpdated = nil
    }
    
    // Rate-aware network helper moved from AppViewModel+Helpers
    nonisolated static func rateAwareNetwork(
        from interfaces: [NetworkInterfaceSample],
        previous: [NetworkInterfaceSample]
    ) -> [NetworkInterfaceSample] {
        let maxNetworkHistorySamples = 240
        let previousByName = Dictionary(
            uniqueKeysWithValues: previous.map { ($0.name, $0) }
        )
        var updatedInterfaces: [NetworkInterfaceSample] = []
        // Simple rate calc: assume 1s interval roughly, or just push to history.
        // Real implementation would use timestamps. For UI sparklines, raw history is fine.

        for interface in interfaces {
            let previousSample = previousByName[interface.name]
            var rxHist = previousSample?.rxHistory ?? []
            var txHist = previousSample?.txHistory ?? []

            rxHist.append(interface.rxBytesPerSec)
            txHist.append(interface.txBytesPerSec)
            if rxHist.count > maxNetworkHistorySamples {
                rxHist.removeFirst(rxHist.count - maxNetworkHistorySamples)
            }
            if txHist.count > maxNetworkHistorySamples {
                txHist.removeFirst(txHist.count - maxNetworkHistorySamples)
            }

            let sample = NetworkInterfaceSample(
                id: interface.id,
                name: interface.name,
                ipv4: interface.ipv4Address,
                ipv6: interface.ipv6Address,
                rxBytesPerSec: interface.rxBytesPerSec,
                txBytesPerSec: interface.txBytesPerSec,
                rxTotalBytes: interface.rxTotalBytes,
                txTotalBytes: interface.txTotalBytes,
                isUp: interface.isUp,
                isDefaultRoute: interface.isDefaultRoute,
                speed: interface.speed,
                rxHistory: rxHist,
                txHistory: txHist
            )
            updatedInterfaces.append(sample)
        }
        return updatedInterfaces
    }
}
