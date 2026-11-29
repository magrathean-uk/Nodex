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
    /// The command only reads (re-running it changes nothing), so the transport may send it again on another
    /// channel when the shell loses it. False unless the caller says so: a mutating command is never re-sent (#7).
    public var isReadOnly: Bool

    public init(
        rawCommand: String,
        timeout: TimeInterval,
        transport: RemoteCommandTransport = .shell(channel: .ops),
        privilege: RemoteCommandPrivilege = .user,
        isReadOnly: Bool = false
    ) {
        self.rawCommand = rawCommand
        self.timeout = timeout
        self.transport = transport
        self.privilege = privilege
        self.isReadOnly = isReadOnly
    }

    public static func shell(
        _ rawCommand: String,
        timeout: TimeInterval,
        channel: RemoteCommandChannel = .ops,
        privilege: RemoteCommandPrivilege = .user,
        readOnly: Bool = false
    ) -> RemoteCommandPlan {
        RemoteCommandPlan(
            rawCommand: rawCommand,
            timeout: timeout,
            transport: .shell(channel: channel),
            privilege: privilege,
            isReadOnly: readOnly
        )
    }

    public static func direct(
        _ rawCommand: String,
        timeout: TimeInterval,
        privilege: RemoteCommandPrivilege = .user,
        readOnly: Bool = false
    ) -> RemoteCommandPlan {
        RemoteCommandPlan(
            rawCommand: rawCommand,
            timeout: timeout,
            transport: .direct,
            privilege: privilege,
            isReadOnly: readOnly
        )
    }

    public func requiringSudo() -> RemoteCommandPlan {
        var plan = self
        plan.privilege = .sudo
        return plan
    }
}
