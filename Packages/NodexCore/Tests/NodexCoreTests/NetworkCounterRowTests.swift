import Testing

@testable import NodexCore

struct NetworkCounterRowTests {
    @Test(arguments: ["eth0", "face0", "Internet0", "Inter", "face"])
    func anyNameIsRead(name: String) {
        let row = NetworkCounterRow(line: "  \(name): 1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0")
        #expect(row?.name == name)
        #expect(row?.rxBytes == 1000)
        #expect(row?.txBytes == 2000)
    }

    /// Older kernels print no space after the colon once a number fills its column.
    @Test func numberDirectlyAfterTheColonIsRead() {
        let row = NetworkCounterRow(line: "eth0:1000 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0")
        #expect(row?.rxBytes == 1000)
    }

    @Test(arguments: [
        "Inter-|   Receive                                                |  Transmit",
        " face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed",
        "", "eth0:",
    ])
    func headerAndEmptyLinesAreNoRow(line: String) {
        #expect(NetworkCounterRow(line: line) == nil)
    }

    @Test func zeroIsAReadingAndOtherColumnsDoNotMatter() {
        let row = NetworkCounterRow(line: "eth0: 0 n/a - 0 0 0 0 x 0 n/a 0 0 0 0 0 x")
        #expect(row?.rxBytes == 0)
        #expect(row?.txBytes == 0)
    }

    @Test(arguments: [
        "eth0: n/a 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0",  // receive unreadable
        "eth0: 1000 10 0 0 0 0 0 0 n/a 20 0 0 0 0 0 0",  // transmit unreadable
        "eth0: 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0",  // receive missing
        "eth0: 1000 10 0 0 0 0 0 0 20 0 0 0 0 0 0",  // transmit missing
        "eth0: 1000 10 0 0 0 0 0 0 20",  // cut off
        "eth0: -1 10 0 0 0 0 0 0 2000 20 0 0 0 0 0 0",
        "eth0: 1000 10 0 0 0 0 0 0 9223372036854775808 20 0 0 0 0 0 0",
    ])
    func rowWithoutBothByteTotalsIsDeclined(line: String) {
        #expect(NetworkCounterRow(line: line) == nil)
    }
}
