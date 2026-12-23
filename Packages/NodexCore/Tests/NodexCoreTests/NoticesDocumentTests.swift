import Testing
@testable import NodexCore

struct NoticesDocumentTests {
    @Test
    func headingsParagraphsAndFences() {
        let blocks = NoticesDocument.blocks(from: "# Notices\n\nFirst line\n  indented line\n\n---\n```text\nMIT License\n\n#1 is no heading\n```\n")
        #expect(blocks == [
            .heading("Notices"), .text("First line\n  indented line"), .text("MIT License"), .text("#1 is no heading"),
        ])
    }

    @Test
    func tableRowsShowOneCellToALine() {
        let blocks = NoticesDocument.blocks(from: "| Component | Version |\n| --- | :---: |\n| SwiftNIO | 2.104.0 |\r\nAfter")
        #expect(blocks == [.text("Component\nVersion"), .text("SwiftNIO\n2.104.0"), .text("After")])
    }

    @Test
    func emptyInputGivesNothing() {
        #expect(NoticesDocument.blocks(from: "").isEmpty)
        #expect(NoticesDocument.blocks(from: "\n\n```\n").isEmpty)
    }
}
