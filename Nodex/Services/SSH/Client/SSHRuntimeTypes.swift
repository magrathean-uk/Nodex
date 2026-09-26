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
    var connectionAttemptID: UUID?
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
        connectionTask = nil
        connectionAttemptID = nil
        let oldChannel = channel
        channel = nil
        if let oldChannel {
            try? await oldChannel.close()
        }
    }

    deinit {
        connectionTask?.cancel()
    }
}
