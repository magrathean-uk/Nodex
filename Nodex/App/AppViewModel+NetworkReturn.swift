import Foundation
import Network
import NodexCore

extension AppViewModel {
    /// Waits before the next reconnect attempt. True when the device got a network back since the last wait, also
    /// during the attempt in between; that ends the wait at once.
    func waitForRetry(_ delay: TimeInterval) async -> Bool {
        let watch = networkReturnWatch ?? NetworkReturnWatch()
        networkReturnWatch = watch
        return await watch.wait(delay)
    }

    func stopWatchingNetwork() {
        networkReturnWatch = nil
    }
}

/// Watches the network for as long as one reconnect lasts. A watch for each wait would miss what happens during an
/// attempt, and that can take 30 seconds.
@MainActor
final class NetworkReturnWatch {
    private let monitor = NWPathMonitor()
    private var detector = NetworkReturnDetector()
    private var sleeper: Task<Void, Never>?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let isUsable = path.status == .satisfied
            Task { @MainActor in self?.report(isUsable: isUsable) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    deinit { monitor.cancel() }

    func wait(_ delay: TimeInterval) async -> Bool {
        if !detector.hasNews {
            let sleeper = Task { _ = try? await Task.sleep(for: .seconds(delay)) }
            self.sleeper = sleeper
            await withTaskCancellationHandler {
                await sleeper.value
            } onCancel: {
                sleeper.cancel()
            }
            self.sleeper = nil
        }
        return detector.takeNews()
    }

    private func report(isUsable: Bool) {
        detector.observe(isUsable: isUsable)
        if detector.hasNews { sleeper?.cancel() }
    }
}
