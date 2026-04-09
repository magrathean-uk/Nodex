import Testing
@testable import NodexLogicChecks

struct SubscriptionProductIDParserTests {
    @Test func parserSplitsCommaWhitespaceAndSemicolonSeparatedIDs() {
        let parsed = SubscriptionProductIDParser.parse(" yearly.main, monthly.main ; trial.main  ")
        #expect(parsed == ["yearly.main", "monthly.main", "trial.main"])
    }

    @Test func parserDropsEmptySegments() {
        let parsed = SubscriptionProductIDParser.parse(" , ;  one   two ,, ")
        #expect(parsed == ["one", "two"])
    }
}
