import Foundation
import NIOCore
import NIOPosix

struct SSHServerID: Hashable, Sendable {
    let host: String
    let port: Int
    let username: String

    init(_ config: HostConfig) {
        host = config.hostname
        port = config.port
        username = config.username
    }
}

final class SSHActiveConnection: @unchecked Sendable {
    let hostConfig: HostConfig
    let group: MultiThreadedEventLoopGroup
    var channel: Channel?
    var connectionTask: Task<Channel, Error>?
    let authTracker: AuthAttemptTracker?

    init(
        hostConfig: HostConfig,
        authTracker: AuthAttemptTracker?,
        group: MultiThreadedEventLoopGroup
    ) {
        self.hostConfig = hostConfig
        self.group = group
        self.authTracker = authTracker
    }

    func close() async {
        connectionTask?.cancel()
        channel?.close(promise: nil)
        channel = nil
    }

    deinit {
        connectionTask?.cancel()
    }
}
