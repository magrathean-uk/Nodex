import Foundation
import Testing
@testable import NodexCore

struct ServerMetadataPolicyTests {
    @Test
    func normalizeGroupDropsEmptyWhitespace() {
        #expect(ServerMetadataPolicy.normalizeGroup("  Prod  ") == "Prod")
        #expect(ServerMetadataPolicy.normalizeGroup("   ") == nil)
        #expect(ServerMetadataPolicy.normalizeGroup(nil) == nil)
    }

    @Test
    func parseTagsTrimsDeduplicatesAndSorts() {
        let parsed = ServerMetadataPolicy.parseTags(" web,  ssh ; db\nweb  , api ")

        #expect(parsed == ["api", "db", "ssh", "web"])
    }
}
