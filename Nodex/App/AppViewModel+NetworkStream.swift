import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func stopNetworkStreaming() async {
        networkStreamTask?.cancel()
        networkStreamTask = nil
        networkStreamToken = UUID()
        isNetworkStreaming = false
        lastNetworkFrameAt = nil
        await networkMonitor.stopMonitoring()
    }

    func startNetworkStreaming() {
        guard connectionState == .connected else { return }
        networkStreamTask?.cancel()
        let token = UUID()
        networkStreamToken = token
        isNetworkStreaming = true
        lastNetworkFrameAt = nil
        // The server selected now: a start that runs after a switch still streams, and reports, this one (D46).
        let host = hostConfig
        let serverID = host.id
        networkStreamTask = Task { [weak self] in
            guard let self else { return }
            // Subscribed before the stream starts, so a stream that ends at once (a held server) ends this loop.
            let updates = await networkMonitor.updates()
            // A Stop (or a newer Start) while this awaited its subscription: start no hidden monitor (D48).
            guard !Task.isCancelled, networkStreamToken == token else { return }
            // Through the gate; a rejected credential or key ends the stream and holds the server (D42).
            await networkMonitor.startMonitoring(host: host, client: sshClient) { [weak self] error in
                await self?.stopForHostKeyFailure(error, serverID: serverID)
            }
            defer {
                Task { @MainActor in
                    guard self.networkStreamToken == token else { return }
                    self.isNetworkStreaming = false
                    self.lastNetworkFrameAt = nil
                    self.networkStreamTask = nil
                }
            }

            for await rates in updates {
                guard self.mayApplyResult(for: serverID), self.networkStreamToken == token else { break }
                // Every update is one valid frame; the first only sets the baseline and carries no rates.
                self.lastNetworkFrameAt = Date()

                // Re-map the network array to apply updates
                self.network = self.network.map { sample in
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
                        rxHistory: sample.rxHistory,
                        txHistory: sample.txHistory,
                        linkState: sample.linkState
                    )
                }
            }
        }
    }
}
