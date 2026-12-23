import Foundation

public enum ProcessSort: String, Codable, CaseIterable, Sendable {
    case cpu
    case memory
    case pid

    var psSortToken: String {
        switch self {
        case .cpu: return "-%cpu"
        case .memory: return "-%mem"
        case .pid: return "pid"
        }
    }
}

public enum ProcessInspectorPolicyError: Error, Equatable, Sendable {
    case invalidPID
    case invalidPriority
}

public enum ProcessInspectorPolicy {
    public static func listCommand(sort: ProcessSort, limit: Int) -> String {
        let clamped = max(5, min(limit, 200))
        return "ps -eo pid,ppid,user,%cpu,%mem,stat,etime,comm,args --sort=\(sort.psSortToken) | head -n \(clamped + 1)"
    }

    public static func reniceCommand(pid: Int, priority: Int) throws -> String {
        try validatePID(pid)
        guard (-20...19).contains(priority) else { throw ProcessInspectorPolicyError.invalidPriority }
        return "renice -n \(priority) -p \(pid)"
    }

    public static func openFilesCommand(pid: Int, limit: Int) throws -> String {
        try validatePID(pid)
        let clamped = max(1, min(limit, 200))
        return "lsof -p \(pid) 2>/dev/null | head -n \(clamped)"
    }

    public static func socketsCommand(pid: Int) throws -> String {
        try validatePID(pid)
        return "ss -tpn 2>/dev/null | grep -E 'pid=\(pid),' || true"
    }

    private static func validatePID(_ pid: Int) throws {
        guard (1...4_194_304).contains(pid) else { throw ProcessInspectorPolicyError.invalidPID }
    }
}
