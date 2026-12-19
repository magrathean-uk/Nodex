//
//  PollingService.swift
//  Nodex
//
//  Owns poll delta-state and timing, extracted from AppViewModel.
//

import Foundation
import NodexCore

@MainActor
final class PollingService {
    
    // Delta state for computing rates between polls
    var previousCPUSummary: CPUSummary?
    var previousNetDevRaw: String?
    var previousDiskstatsRaw: String?
    
    // Timing
    var lastSlowPollDate: Date?
    var lastPublicIPUpdated: Date?

    /// The server whose lm-sensors temperature fallback already ran on this connection (cleared by reset()).
    var sensorsFallbackSettledServerID: UUID?
    /// The server whose CPU temperature comes from lm-sensors on this connection, refreshed each slow poll.
    var sensorsSourceServerID: UUID?
    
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
        sensorsFallbackSettledServerID = nil
        sensorsSourceServerID = nil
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
                // Fast polls only include counters. Keep addresses and other
                // static fields until the next static poll refreshes them.
                ipv4: interface.ipv4Address ?? previousSample?.ipv4Address,
                ipv6: interface.ipv6Address ?? previousSample?.ipv6Address,
                rxBytesPerSec: interface.rxBytesPerSec,
                txBytesPerSec: interface.txBytesPerSec,
                rxTotalBytes: interface.rxTotalBytes,
                txTotalBytes: interface.txTotalBytes,
                isUp: interface.linkState == .notReported ? (previousSample?.isUp ?? interface.isUp) : interface.isUp,
                isDefaultRoute: interface.isDefaultRoute || (previousSample?.isDefaultRoute ?? false),
                speed: interface.speed ?? previousSample?.speed,
                rxHistory: rxHist,
                txHistory: txHist,
                // Fast polls carry no link state; keep what the static poll reported.
                linkState: interface.linkState == .notReported ? (previousSample?.linkState ?? .notReported) : interface.linkState
            )
            updatedInterfaces.append(sample)
        }
        return updatedInterfaces
    }

    /// While the live stream owns the active rates, a core poll adds only metadata: every interface keeps the
    /// rates and history it already has, so an older poll never replaces a newer stream reading.
    nonisolated static func keepingRates(
        of current: [NetworkInterfaceSample], in polled: [NetworkInterfaceSample]
    ) -> [NetworkInterfaceSample] {
        let currentByName = Dictionary(current.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        return polled.map { sample in
            guard let existing = currentByName[sample.name] else { return sample }
            return NetworkInterfaceSample(
                id: sample.id, name: sample.name, ipv4: sample.ipv4 ?? existing.ipv4,
                ipv6: sample.ipv6 ?? existing.ipv6,
                rxBytesPerSec: existing.rxBytesPerSec, txBytesPerSec: existing.txBytesPerSec,
                rxTotalBytes: sample.rxTotalBytes, txTotalBytes: sample.txTotalBytes,
                isUp: sample.isUp, isDefaultRoute: sample.isDefaultRoute, speed: sample.speed,
                rxHistory: existing.rxHistory, txHistory: existing.txHistory, linkState: sample.linkState)
        }
    }
}
