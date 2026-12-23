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

public enum ProcessInspectorPolicy {
    public static func listCommand(sort: ProcessSort, limit: Int) -> String {
        let clamped = max(5, min(limit, 200))
        return "ps -eo pid,ppid,user,%cpu,%mem,stat,etime,comm,args --sort=\(sort.psSortToken) | head -n \(clamped + 1)"
    }
}
