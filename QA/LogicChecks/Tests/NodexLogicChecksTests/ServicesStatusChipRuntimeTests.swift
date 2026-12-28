import Foundation
import Testing

/// Runs the app's own chip of the Services header, with the app's freshness helper and the NodexCore policy, on a
/// synthetic clock (#210). Only the view model's stored state and the drawing of the chip are stand-ins.
struct ServicesStatusChipRuntimeTests {
    private static let output: Result<[String], any Error> = Result {
        let declaration = ConnectionLifecycleRuntimeTests.declaration
        let program = """
            import NodexCore
            \(try declaration("enum ConnectionState:", "Nodex/Models/Models.swift"))
            \(try declaration("enum DSChipStyle {", "Nodex/Core/DesignSystem/Components.swift"))
            struct DSChip {
                let text: String
                let style: DSChipStyle
                var icon: String? = nil
            }
            final class ViewModel {
                var connectionState = ConnectionState.connected
                var servicesError: String?
                var listed: Date?
                var readings = 0
                /// The freshness helper asks for this once per call.
                var lastServicesListed: Date? { readings += 1; return listed }
                let pollingPolicyInput = PollingPolicyInput(serverPollIntervalSeconds: 60)
                \(try declaration("func servicesFreshnessPresentation(", "Nodex/App/AppViewModel.swift"))
            }
            struct Header {
                let viewModel: ViewModel
                let failedCount: Int
                \(try declaration("func serviceStatusChip(", "Nodex/UI/Screens/Services/ServicesView.swift"))
            }

            """ + scenarios
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// The services cadence is 60 seconds here, so a listing is live up to 90 seconds and delayed up to 180.
    private static let scenarios = #"""
        let listed = Date(timeIntervalSince1970: 1_000_000)
        func show(_ name: String, _ state: ConnectionState = .connected, age: Double?, error: String? = nil, failed: Int = 0) {
            let viewModel = ViewModel()
            viewModel.connectionState = state
            viewModel.servicesError = error
            viewModel.listed = age == nil ? nil : listed
            let chip = Header(viewModel: viewModel, failedCount: failed)
                .serviceStatusChip(now: listed.addingTimeInterval(age ?? 0))
            print("\(name): \(chip.text), \(chip.style), \(chip.icon ?? "none"), \(viewModel.readings)")
        }
        show("connecting", .connecting, age: 0, failed: 1)
        show("disconnected", .disconnected, age: 0, failed: 1)
        show("error", .error(message: "refused"), age: 0, failed: 1)
        show("first listing", age: nil)
        show("first listing failed", age: nil, error: "timed out")
        for age in [-5.0, 0, 90, 90.5, 180, 180.5] {
            show("\(age)", age: age)
            show("\(age) with failed units", age: age, failed: 2)
            show("\(age) with a failed poll", age: age, error: "timed out")
        }
        """#

    /// Each line is the text, the style and the icon, and how often the freshness was read for them.
    @Test func textStyleAndIconComeFromOneReading() throws {
        let live = "Live, statusSuccess, checkmark.circle.fill, 1"
        let failed = "Needs attention, statusDanger, exclamationmark.triangle.fill, 1"
        let delayed = "Delayed, statusWarning, clock.badge.exclamationmark, 1"
        let stale = "Stale, statusDanger, exclamationmark.triangle.fill, 1"
        var expected = [
            "connecting: Connecting, statusWarning, bolt.horizontal, 0",
            "disconnected: Offline, statusNeutral, wifi.slash, 0",
            "error: Error, statusNeutral, xmark.circle.fill, 0",
            "first listing: Syncing, statusWarning, clock.badge.questionmark, 1",
            "first listing failed: Unavailable, statusWarning, clock.badge.questionmark, 1",
        ]
        // Failed units show only on a live listing. A failed poll changes nothing by itself: the chip ages.
        for (age, plain, withFailedUnits) in [
            ("-5.0", live, failed), ("0.0", live, failed), ("90.0", live, failed),
            ("90.5", delayed, delayed), ("180.0", delayed, delayed), ("180.5", stale, stale),
        ] {
            expected += [
                "\(age): \(plain)", "\(age) with failed units: \(withFailedUnits)", "\(age) with a failed poll: \(plain)",
            ]
        }
        #expect(try Self.output.get() == expected)
    }

    /// The clock redraws the chip without a new listing, and the chip is made in one call per tick.
    @Test func theClockPassesItsDateToOneCall() throws {
        let view = SourceScan.stripCommentsAndStrings(try SourceHarness.text("Nodex/UI/Screens/Services/ServicesView.swift"))
        let clock = try #require(view.range(of: "TimelineView(.periodic(from: .now, by: 5)) { context in"))
        #expect(view[clock.upperBound...].prefix(80).contains("serviceStatusChip(now: context.date)"))
        #expect(view.components(separatedBy: "servicesFreshnessPresentation(").count == 2)
    }
}
