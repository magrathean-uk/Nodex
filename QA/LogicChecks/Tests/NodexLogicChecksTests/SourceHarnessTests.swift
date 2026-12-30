import Foundation
import Testing

/// The scanner that reads the app's sources for the tests.
struct SourceHarnessTests {
    @Test func parenthesesInInterpolatedStringsAndCommentsDoNotHideFollowingCode() throws {
        let source = #"""
            let text = "\(format("(", /* ) */ value))"
            // removed comment
            let sentinel = true
            """#
        let withoutComments = try SourceScan.stripComments(source)
        #expect(withoutComments.contains(#"let text = "\(format("(", /* ) */ value))""#))
        #expect(!withoutComments.contains("removed comment"))
        let withoutLiterals = SourceScan.stripCommentsAndStrings(source)
        #expect(!withoutLiterals.contains("format("))
        #expect(withoutLiterals.contains("let sentinel = true"))
    }
}
