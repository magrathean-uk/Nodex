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

    @Test
    func joinTagsUsesStableCommaSeparator() {
        #expect(ServerMetadataPolicy.joinedTags(["api", "db"]) == "api, db")
        #expect(ServerMetadataPolicy.joinedTags([]) == "")
    }
}
