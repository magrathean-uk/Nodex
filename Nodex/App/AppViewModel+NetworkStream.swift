import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// `screen` names one view in one window: two windows can show the same screen.
    func networkStreamScreenAppeared(_ screen: String) {
        _ = networkStreamScreens.add(screen)
    }

    /// Opening an interface takes the list off screen, so the stream ends once neither screen is left; it never
    /// keeps running unseen. One screen may leave before the next has appeared, hence the short wait.
    func networkStreamScreenDisappeared(_ screen: String) async {
        guard networkStreamScreens.remove(screen) else { return }
        try? await Task.sleep(for: .milliseconds(500))
        guard networkStreamScreens.isEmpty else { return }
        await endNetworkStreaming()
    }

    /// A window shows another tab. The stream goes on while a screen of it is open in any window; the screen that
    /// this window left lets go of it by itself.
    func endUnseenNetworkStreaming() async {
        guard networkStreamScreens.isEmpty else { return }
        await endNetworkStreaming()
    }

    /// The user turned the stream off or left its screens.
    func endNetworkStreaming() async {
        networkStreamServerID = nil
        await stopNetworkStreaming()
    }

    /// Connected again, or back in the app: the stream that the user had on for this server goes on.
    func resumeNetworkStreaming() {
        guard let requested = networkStreamServerID, networkStreamTask == nil else { return }
        guard requested == hostConfig.id else {
            networkStreamServerID = nil
            return
        }
        startNetworkStreaming()
    }

    /// Ends the running stream only. The user's request stays, so that a failed poll does not turn it off.
    func stopNetworkStreaming() async {
        networkStreamTask?.cancel()
        networkStreamTask = nil
        networkStreamToken = UUID()
        isNetworkStreaming = false
        networkStreamRequestedAt = nil
        lastNetworkFrameAt = nil
        await networkMonitor.stopMonitoring()
    }

    func startNetworkStreaming() {
        guard connectionState == .connected else { return }
        networkStreamServerID = hostConfig.id
        networkStreamTask?.cancel()
        let token = UUID()
        networkStreamToken = token
        isNetworkStreaming = true
        networkStreamRequestedAt = Date()
        lastNetworkFrameAt = nil
        // The server selected now: a start that runs after a switch still streams, and reports, this one (D46).
        let host = hostConfig
        let serverID = host.id
        networkStreamTask = Task { [weak self] in
            guard let self else { return }
            defer {
                Task { @MainActor in
                    guard self.networkStreamToken == token else { return }
                    self.isNetworkStreaming = false
                    self.networkStreamRequestedAt = nil
                    self.lastNetworkFrameAt = nil
                    self.networkStreamTask = nil
                }
            }
            if isDemoMode {
                await runDemoNetworkStream(token: token)
                return
            }
            // Subscribed before the stream starts, so a stream that ends at once (a held server) ends this loop.
            let updates = await networkMonitor.updates()
            // A Stop (or a newer Start) while this awaited its subscription: start no hidden monitor (D48).
            guard !Task.isCancelled, networkStreamToken == token else { return }
            // Through the gate; a rejected credential or key ends the stream and holds the server (D42).
            await networkMonitor.startMonitoring(host: host, client: sshClient) { [weak self] error in
                await self?.stopForHostKeyFailure(error, serverID: serverID)
            }

            for await rates in updates {
                guard self.mayApplyResult(for: serverID), self.networkStreamToken == token else { break }
                self.applyNetworkStreamRates(rates)
            }
        }
    }

    /// The demo server does not exist: its live rates are made up here and no connection is opened.
    private func runDemoNetworkStream(token: UUID) async {
        while !Task.isCancelled, isDemoMode, networkStreamToken == token {
            applyNetworkStreamRates([
                "eth0": (rx: Int64.random(in: 1_000...500_000), tx: Int64.random(in: 1_000...200_000))
            ])
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Every update is one valid frame; the first only sets the baseline and carries no rates.
    private func applyNetworkStreamRates(_ rates: [String: (rx: Int64, tx: Int64)]) {
        lastNetworkFrameAt = Date()
        network = network.map { sample in
            guard let rate = rates[sample.name] else { return sample }
            return NetworkInterfaceSample(
                id: sample.id,
                name: sample.name,
                ipv4: sample.ipv4,
                ipv6: sample.ipv6,
                rxBytesPerSec: Double(rate.rx),
                txBytesPerSec: Double(rate.tx),
                rxTotalBytes: sample.rxTotalBytes,
                txTotalBytes: sample.txTotalBytes,
                isUp: sample.isUp,
                isDefaultRoute: sample.isDefaultRoute,
                speed: sample.speed,
                linkState: sample.linkState
            )
        }
    }
}
