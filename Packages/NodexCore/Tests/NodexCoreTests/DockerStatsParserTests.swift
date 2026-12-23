import Testing
@testable import NodexCore

struct DockerStatsParserTests {
    @Test func dockerFixtureSizesParseToBytes() throws {
        let rows = DockerOutputParser.stats(raw: try DockerFixture.load("docker-stats.jsonl"))
        let row = try #require(rows.first)
        #expect(row.name == "nx-d")
        #expect(row.id == "dc6c9c4cc261")
        // "1.773MiB / 3.814GiB", "2.41kB / 777B", "1.55MB / 21MB"
        #expect(row.memUsageBytes == 1_859_125)
        #expect(row.memLimitBytes == 4_095_251_317)
        #expect(row.netRxBytes == 2_410)
        #expect(row.netTxBytes == 777)
        #expect(row.blockReadBytes == 1_550_000)
        #expect(row.blockWriteBytes == 21_000_000)
        #expect(row.memPercent == 0.05)
        #expect(row.pids == 1)
    }

    @Test func podmanFixtureNumbersAreBytes() throws {
        let rows = DockerOutputParser.stats(raw: try DockerFixture.load("podman-stats.jsonl"))
        let row = try #require(rows.first)
        #expect(row.name == "nx-a")
        #expect(row.id == "22b48294473b261de82fecd145eab043ac117edbe3e63c40667cee9bc63263ad")
        #expect(row.memUsageBytes == 1_667_072)
        #expect(row.memLimitBytes == 4_095_193_088)
        #expect(row.netRxBytes == 2_966)   // Network.eth0.RxBytes
        #expect(row.netTxBytes == 1_279)   // Network.eth0.TxBytes
        #expect(row.blockReadBytes == 0)
        #expect(row.blockWriteBytes == 0)
        let memPercent = try #require(row.memPercent)
        let cpuPercent = try #require(row.cpuPercent)
        #expect(abs(memPercent - 0.04070801947983753) < 1e-12)
        #expect(abs(cpuPercent - 0.035607398697308335) < 1e-12)
        #expect(row.pids == 1)
    }

    static let sizes: [(String, Int64?)] = [
        ("4.926MiB", 5_165_285),
        ("7.67GiB", 8_235_599_790),
        ("1.2kB", 1_200),
        ("1.5MB", 1_500_000),
        ("1.5GB", 1_500_000_000),
        ("2TB", 2_000_000_000_000),
        ("2TiB", 2_199_023_255_552),
        ("3KiB", 3_072),
        ("0B", 0),
        ("777B", 777),
        ("4.926 MiB", 5_165_285),
        ("  12 kB ", 12_000),
        ("1.5mb", 1_500_000),
        // Not a size: no reading, unlike "0B" above.
        ("--", nil),
        ("", nil),
        ("N/A", nil),
        ("garbage", nil),
        ("1.5XB", nil),
        ("-5B", nil),
        ("99999999999999999999GiB", Int64.max),
        // Docker's three-significant-digit formatter prints 999,500..999,999 bytes as "1e+03kB".
        ("1e+03kB", 1_000_000),
        ("1e+03MB", 1_000_000_000),
        ("1E+03kB", 1_000_000),
        // Synthetic boundary inputs, not captured output.
        ("1eB", nil),
        ("1e999B", Int64.max),
    ]

    @Test(arguments: DockerStatsParserTests.sizes)
    func sizeUnits(input: String, expected: Int64?) {
        #expect(DockerOutputParser.bytes(fromSize: input) == expected)
    }

    @Test func dockerExponentSizeInNetIO() {
        // NetIO "1e+03kB / 777B" is what Docker prints for 999,500..999,999 bytes received.
        let raw = #"{"ID":"x","Name":"n","NetIO":"1e+03kB / 777B","BlockIO":"1e+03kB / 1e+03kB"}"#
        let row = DockerOutputParser.stats(raw: raw).first
        #expect(row?.netRxBytes == 1_000_000)
        #expect(row?.netTxBytes == 777)
        #expect(row?.blockReadBytes == 1_000_000)
        #expect(row?.blockWriteBytes == 1_000_000)
    }

    @Test func podmanTerminalPrefixDoesNotHideTheFirstRow() throws {
        // Podman 6.2.0 on a pty prints ESC[2J ESC[1;1H before the rows, with no newline.
        let fixture = try DockerFixture.load("podman-stats.jsonl")
        let clear = "\u{1B}[2J\u{1B}[1;1H"
        for raw in [clear + fixture,
                    clear + fixture.replacingOccurrences(of: "\n", with: "\r\n"),
                    clear + fixture + "\n" + clear + fixture] {
            let rows = DockerOutputParser.stats(raw: raw)
            #expect(rows.count == (raw.components(separatedBy: "ContainerID").count - 1))
            #expect(rows.first?.name == "nx-a")
            #expect(rows.first?.netRxBytes == 2_966)
            #expect(rows.last?.pids == 1)
        }
    }

    @Test func malformedPIDsNeverTrap() {
        // Synthetic boundary inputs, not captured output.
        func pids(_ value: String) -> Int? {
            DockerOutputParser.stats(raw: #"{"ID":"s","PIDs":\#(value)}"#).first?.pids
        }
        #expect(pids(#""NaN""#) == nil)
        #expect(pids(#""inf""#) == nil)
        #expect(pids(#""-infinity""#) == nil)
        #expect(pids(#""-5""#) == nil)
        #expect(pids(#""0""#) == 0)
        #expect(pids(#""9223372036854775807""#) == Int.max)
        #expect(pids("1e30") == Int.max)
        #expect(pids("-3") == nil)
        #expect(pids("12") == 12)
    }

    @Test func podman4NumericNetFields() {
        // Hand-written from Podman 4.9.5's raw stats field names (NetInput, NetOutput); not captured.
        let raw = #"{"ContainerID":"c","Name":"n","MemUsage":10,"MemLimit":20,"NetInput":2966,"NetOutput":1279,"BlockInput":5,"BlockOutput":6,"PIDs":2}"#
        let row = DockerOutputParser.stats(raw: raw).first
        #expect(row?.netRxBytes == 2_966)
        #expect(row?.netTxBytes == 1_279)
        #expect(row?.blockReadBytes == 5)
    }

    @Test func interfaceCountersSaturate() {
        // Synthetic boundary input, not captured output.
        let raw = #"{"ContainerID":"c","Name":"n","Network":{"eth0":{"RxBytes":9223372036854775807,"TxBytes":9223372036854775807},"eth1":{"RxBytes":1,"TxBytes":5}},"NetInput":1}"#
        let row = DockerOutputParser.stats(raw: raw).first
        #expect(row?.netRxBytes == Int64.max)
        #expect(row?.netTxBytes == Int64.max)
    }

    /// Docker prints "--" for a container whose statistics it could not read. That is not an idle container.
    @Test func missingReadingsAreNotZero() throws {
        let unread = #"{"ID":"x","Name":"n","CPUPerc":"--","MemUsage":"-- / --","MemPerc":"--","NetIO":"oops","BlockIO":"","PIDs":"--"}"#
        let absent = #"{"ID":"y","Name":"m"}"#
        let rows = DockerOutputParser.stats(raw: unread + "\n" + absent)
        #expect(rows.count == 2)
        for row in rows {
            #expect(row.cpuPercent == nil)
            #expect(row.memUsageBytes == nil)
            #expect(row.memLimitBytes == nil)
            #expect(row.memPercent == nil)
            #expect(row.netRxBytes == nil)
            #expect(row.netTxBytes == nil)
            #expect(row.blockReadBytes == nil)
            #expect(row.blockWriteBytes == nil)
            #expect(row.pids == nil)
        }
        let idle = #"{"ID":"z","CPUPerc":"0.00%","MemUsage":"0B / 0B","MemPerc":"0.00%","NetIO":"0B / 0B","BlockIO":"0B / 0B","PIDs":"0"}"#
        let row = try #require(DockerOutputParser.stats(raw: idle).first)
        #expect(row.cpuPercent == 0)
        #expect(row.memUsageBytes == 0)
        #expect(row.netTxBytes == 0)
        #expect(row.blockWriteBytes == 0)
        #expect(row.pids == 0)
    }
}
