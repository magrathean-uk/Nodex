import Foundation

/// What sudo said about the passwords of each server. The rejected ones are kept as hashes, and only in memory.
///
/// Nodex sends a saved password by itself, with a journal read for example. Servers lock an account after a few
/// failed attempts, so a password that sudo rejected is not sent again unless the user types it. That outlives a
/// connection: a server that did not take a password before a reconnect does not take it after one.
public struct SudoPasswordMemory<Server: Hashable & Sendable>: Sendable {
    /// Changes whenever something happens that a caller, who waited meanwhile, has to know.
    public struct Moment: Equatable, Sendable {
        /// Connections of the server that ended.
        public fileprivate(set) var connection = 0
        /// Times the saved password was changed.
        public fileprivate(set) var credentials = 0
        /// Times sudo took a password.
        public fileprivate(set) var unlocks = 0
    }

    private var accepted: [Server: String] = [:]
    private var rejected: [Server: Set<Int>] = [:]
    private var moments: [Server: Moment] = [:]

    public init() {}

    public func moment(of server: Server) -> Moment { moments[server] ?? Moment() }

    /// The password that sudo took on the connection that is open now.
    public func acceptedPassword(for server: Server) -> String? { accepted[server] }

    public func wasRejected(_ password: String, for server: Server) -> Bool {
        rejected[server]?.contains(Self.hash(password)) == true
    }

    /// A password the user has just typed is always tried. Any other is refused once sudo has rejected it.
    public func maySend(_ password: String, typed: Bool, to server: Server) -> Bool {
        typed || !wasRejected(password, for: server)
    }

    /// `start` is the moment before the password was sent. Sudo took it, but it is not kept for a connection that
    /// ended meanwhile, or after the user cleared or replaced the password.
    public mutating func accept(_ password: String, for server: Server, since start: Moment) {
        rejected[server]?.remove(Self.hash(password))
        let now = moment(of: server)
        moments[server, default: Moment()].unlocks += 1
        guard !password.isEmpty, now.connection == start.connection, now.credentials == start.credentials else { return }
        accepted[server] = password
    }

    /// Any other password that was rejected before stays rejected.
    public mutating func reject(_ password: String, for server: Server) {
        // An empty line is no password: sudo asked, and there was none to give.
        if !password.isEmpty { rejected[server, default: []].insert(Self.hash(password)) }
        if let kept = accepted[server], kept.utf8.elementsEqual(password.utf8) { accepted[server] = nil }
    }

    /// The accepted password goes with the connection; the rejected ones stay.
    public mutating func connectionEnded(for server: Server) {
        accepted[server] = nil
        moments[server, default: Moment()].connection += 1
    }

    /// The sudo password, the user name or the address was changed, or the server was deleted.
    public mutating func credentialsChanged(for server: Server) {
        accepted[server] = nil
        rejected[server] = nil
        moments[server, default: Moment()].credentials += 1
    }

    /// Of the bytes: two spellings of one text are equal strings, but different passwords.
    private static func hash(_ password: String) -> Int {
        Array(password.utf8).hashValue
    }
}
