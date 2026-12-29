import Foundation

/// Tells whether a request to turn alerts on still stands when iOS answers the permission question. That answer can
/// come late: the user may have turned the alerts off or deleted the server since.
///
/// Only a later "off" ends a request. Two requests for one server do not end each other, because both ask for the
/// same, and each may be for another service or container.
public struct AlertChoices: Sendable {
    /// One request to turn alerts on, for a server or for one service or container on it.
    public struct Request: Sendable {
        fileprivate let serverID: UUID
        fileprivate let subject: HealthRuleSwitch?
        fileprivate let id: UInt64
    }

    private var waiting: [UInt64: Request] = [:]
    private var lastID: UInt64 = 0

    public init() {}

    public mutating func begin(serverID: UUID, subject: HealthRuleSwitch? = nil) -> Request {
        lastID += 1
        let request = Request(serverID: serverID, subject: subject, id: lastID)
        waiting[lastID] = request
        return request
    }

    public func stands(_ request: Request) -> Bool { waiting[request.id] != nil }

    public mutating func end(_ request: Request) { waiting[request.id] = nil }

    /// The alerts of the server were turned off, or it is gone: nothing asked for it before counts any more.
    public mutating func withdraw(serverID: UUID) {
        waiting = waiting.filter { $0.value.serverID != serverID }
    }

    /// The alert for one service or container was turned off. The server's own request stays.
    public mutating func withdraw(_ subject: HealthRuleSwitch, serverID: UUID) {
        waiting = waiting.filter { $0.value.serverID != serverID || $0.value.subject != subject }
    }

    /// Other rules were saved: a service or container they no longer report was turned off there.
    public mutating func rulesChanged(serverID: UUID, from old: [HealthRule], to new: [HealthRule]) {
        waiting = waiting.filter { _, request in
            guard request.serverID == serverID, let subject = request.subject else { return true }
            return !subject.isOn(in: old) || subject.isOn(in: new)
        }
    }

    /// Every server is gone.
    public mutating func withdrawAll() { waiting = [:] }
}
