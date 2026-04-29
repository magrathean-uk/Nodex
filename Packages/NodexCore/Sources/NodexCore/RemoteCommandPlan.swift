import Foundation

public enum RemoteCommandChannel: String, Equatable, Sendable {
    case fast
    case ops
    case logs
}

public enum RemoteCommandTransport: Equatable, Sendable {
    case shell(channel: RemoteCommandChannel)
    case direct
}

public enum RemoteCommandPrivilege: Equatable, Sendable {
    case user
    case sudo
}

public struct RemoteCommandPlan: Equatable, Sendable {
    public var rawCommand: String
    public var timeout: TimeInterval
    public var transport: RemoteCommandTransport
    public var privilege: RemoteCommandPrivilege

    public init(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport = .shell(channel: .ops),
        privilege: RemoteCommandPrivilege = .user
    ) {
        self.rawCommand = rawCommand
        self.timeout = timeout
        self.transport = transport
        self.privilege = privilege
    }

    public static func shell(
        _ rawCommand: String,
        timeout: TimeInterval,
        channel: RemoteCommandChannel = .ops,
        privilege: RemoteCommandPrivilege = .user
    ) -> RemoteCommandPlan {
        RemoteCommandPlan(
            rawCommand: rawCommand,
            timeout: timeout,
            transport: .shell(channel: channel),
            privilege: privilege
        )
    }

    public static func direct(
        _ rawCommand: String,
        timeout: TimeInterval,
        privilege: RemoteCommandPrivilege = .user
    ) -> RemoteCommandPlan {
        RemoteCommandPlan(
            rawCommand: rawCommand,
            timeout: timeout,
            transport: .direct,
            privilege: privilege
        )
    }

    public func requiringSudo() -> RemoteCommandPlan {
        var plan = self
        plan.privilege = .sudo
        return plan
    }
}
