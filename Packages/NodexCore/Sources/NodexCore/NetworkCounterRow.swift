import Foundation

/// The byte totals of one interface in `/proc/net/dev`, read the same way by the poll and by the live stream.
public struct NetworkCounterRow: Equatable, Sendable {
    public let name: String
    public let rxBytes: Int64
    public let txBytes: Int64

    /// The kernel prints eight receive columns and then eight transmit columns.
    private static let columnCount = 16
    private static let transmitBytesColumn = 8

    /// Nil for a line that is no interface row or whose byte totals cannot be read. Only a row has a colon; the two
    /// header lines have none, so an interface may have any name. With a column missing, the position no longer says
    /// what a number means, and a packet count could pass for a byte total.
    public init?(line: some StringProtocol) {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let columns = line[line.index(after: colon)...].split(whereSeparator: \.isWhitespace)
        // Never negative: the difference of two such counters cannot overflow.
        guard columns.count >= Self.columnCount,
            let rx = Int64(columns[0]), let tx = Int64(columns[Self.transmitBytesColumn]), rx >= 0, tx >= 0
        else { return nil }
        name = line[..<colon].trimmingCharacters(in: .whitespaces)
        rxBytes = rx
        txBytes = tx
    }
}
