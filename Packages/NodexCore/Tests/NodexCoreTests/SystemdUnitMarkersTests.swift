import Testing
@testable import NodexCore

struct SystemdUnitMarkersTests {
    @Test(arguments: ["●", "○", "×", "↻", "*", ""])
    func serviceColumnsWithOptionalMarker(marker: String) throws {
        let row = "\(marker) foo.service loaded failed failed Foo"
        let parts = SystemdUnitMarkers.droppingLeadingMarker(
            row.split(whereSeparator: { $0.isWhitespace }))

        try #require(parts.count == 5)
        #expect(parts[0] == "foo.service")
        #expect(SystemdServiceStatePolicy.classify(
            load: String(parts[1]), active: String(parts[2]), sub: String(parts[3])
        ) == .failed)
    }

    @Test func unknownTokenIsPreserved() {
        let parts = "! foo.service loaded failed failed Foo".split(whereSeparator: { $0.isWhitespace })
        #expect(SystemdUnitMarkers.droppingLeadingMarker(parts) == parts)
    }
}
