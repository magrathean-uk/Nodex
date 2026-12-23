import Foundation
import NodexCore
import Testing

/// The licences of the shipped code ask for their notices in every copy, so the app carries them and shows them.
struct ThirdPartyNoticesTests {
    private static let bundled = [
        "NOTICE", "docs/legal/third-party-notices.md", "Packages/swift-nio-ssh/LICENSE.txt",
    ]

    @Test(arguments: bundled)
    func theAppBundleHoldsTheFile(path: String) throws {
        let project = try SourceHarness.text("Nodex.xcodeproj/project.pbxproj")
        #expect(project.contains("path = \(path);") || project.contains("path = \"\(path)\";"))

        let phases = try #require(project.range(of: "/* Begin PBXResourcesBuildPhase section */"))
        let end = try #require(project.range(of: "/* End PBXResourcesBuildPhase section */"))
        let name = (path as NSString).lastPathComponent
        #expect(project[phases.upperBound..<end.lowerBound].contains("/* \(name) in Resources */"))
    }

    @Test
    func theScreenOpensTheSameFiles() throws {
        let settings = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsLegalResetSection.swift")
        #expect(settings.contains(#"("NOTICE", nil), ("third-party-notices", "md"), ("LICENSE", "txt")"#))
        let about = try #require(settings.range(of: "var aboutSection"))
        let reset = try #require(settings.range(of: "var resetSection"))
        #expect(settings[about.upperBound..<reset.lowerBound].contains("ThirdPartyNoticesView()"))
    }

    /// Splitting a file for the screen must not lose a line of a licence.
    @Test(arguments: bundled)
    func everyLineReachesTheScreen(path: String) throws {
        let text = try SourceHarness.text(path)
        let shown = NoticesDocument.blocks(from: text).map { block in
            switch block {
            case .heading(let text), .text(let text): return text
            }
        }
        .joined(separator: "\n")
        let shownLines = Set(shown.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })

        var checked = 0
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("```") && !line.hasPrefix("|") {
            var words = line.trimmingCharacters(in: .whitespaces)
            if words.isEmpty || words == "---" { continue }
            if words.hasPrefix("#") { words = words.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces) }
            #expect(shownLines.contains(words), "missing: \(words)")
            checked += 1
        }
        #expect(checked > 20)
    }
}
