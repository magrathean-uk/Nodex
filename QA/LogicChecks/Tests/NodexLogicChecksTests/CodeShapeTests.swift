import Foundation
import Testing

/// Enforces the code-shape invariants listed in QA/ReleaseSmokeChecklist.md.
struct CodeShapeTests {
    @Test
    func metricRecordDataKeepsItsCompoundIndex() throws {
        let source = try SourceHarness.text("Nodex/Models/Data/MetricRecordData.swift")
        let code = SourceScan.stripCommentsAndStrings(source).filter { !$0.isWhitespace }
        #expect(
            code.contains(#"#Index<MetricRecordData>([\.serverId,\.timestamp],[\.timestamp])"#),
            "MetricRecordData lost its compound index or its timestamp index")
    }

    @Test
    func nodexSourcesHaveNoForceTryCastOrDoubleBang() throws {
        let files = try SourceScan.swiftFiles(roots: ["Nodex/"])
        #expect(files.count > 50, "scan found only \(files.count) files; root moved?")
        for url in files {
            let source = try String(contentsOf: url, encoding: .utf8)
            let hits = SourceScan.forbiddenShapes(in: source)
            #expect(hits.isEmpty, "\(url.lastPathComponent) contains forbidden \(hits)")
        }
    }

    /// `MetricFormatPolicy` divides by 1024 and says KiB. A formatter beside it once said KB for the same number (#201).
    @Test
    func byteSizesUseTheUnitsOfTheMetricPolicy() throws {
        for url in try SourceScan.swiftFiles(roots: ["Nodex/", "NodexWidgets/"]) {
            let code = try SourceScan.stripComments(try String(contentsOf: url, encoding: .utf8))
            for unit in [" KB\"", " MB\"", " GB\"", " TB\""] {
                #expect(!code.contains(unit), "\(url.lastPathComponent) labels a size with\(unit.dropLast())")
            }
        }
        let detail = try SourceHarness.text("Nodex/UI/Screens/Docker/DockerContainerDetailView.swift")
        #expect(SourceScan.stripCommentsAndStrings(detail)
            .contains("MetricFormatPolicy.transferTotals(received: s.netRxBytes, sent: s.netTxBytes)"))
    }

    @Test
    func scannerCatchesForbiddenShapesInCode() {
        #expect(SourceScan.forbiddenShapes(in: "let a = try! f()") == ["try!"])
        #expect(SourceScan.forbiddenShapes(in: "let a = x as! Int") == ["as!"])
        #expect(SourceScan.forbiddenShapes(in: "let a = x!!") == ["!!"])
        #expect(SourceScan.forbiddenShapes(in: "let a = x /* ok */ as! Int // tail") == ["as!"])
    }
}
