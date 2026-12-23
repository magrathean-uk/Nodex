import Foundation
import Testing

/// Runs the app's own service parsers, cut from Parsers.swift by name, on synthetic systemctl output.
struct ServiceListingRuntimeTests {
    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let parsers = "Nodex/Services/SSH/Parsers/Parsers.swift"
        let members = try [
            "static func parseServices(allRaw", "static func addingInstalledServices(", "static func parseServiceLines(",
            "static func parseServicesJSON(", "static func serviceState(",
        ].map { try decl($0, in: parsers) }
        let types = try ["enum ServiceState:", "struct ServiceInfo:"].map { try decl($0, in: "Nodex/Models/Models.swift") }
        let program = """
            import Foundation
            import NodexCore
            \(types.joined(separator: "\n\n"))
            \(try decl("private struct SystemdUnit: Codable {", in: parsers))
            enum Parsers {
            \(members.joined(separator: "\n\n"))
            }
            \(scenarios)
            """
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    static let scenarios = #"""
        func show(_ label: String, _ services: [ServiceInfo]) {
            print("\(label) " + services.map { "\($0.name)=\($0.state)" }.joined(separator: " "))
        }
        let text = """
            nginx.service loaded active running Web server
            missing.service not-found inactive dead missing.service
            removed.service not-found failed failed removed.service
            """
        let json = "[{\"unit\":\"nginx.service\",\"load\":\"loaded\",\"active\":\"active\",\"sub\":\"running\"},"
            + "{\"unit\":\"missing.service\",\"load\":\"not-found\",\"active\":\"inactive\",\"sub\":\"dead\"}]"
        show("text", Parsers.parseServices(allRaw: text))
        show("json", Parsers.parseServices(allRaw: json))
        show("installed", Parsers.addingInstalledServices(
            to: Parsers.parseServices(allRaw: text),
            unitFiles: "backup.service disabled enabled\nold.service masked enabled\nnginx.service enabled enabled", links: ""))
        """#

    /// A name that another unit only mentions is no service of the server; a unit that failed stays listed.
    @Test func namesThatAreNotInstalledAreLeftOut() throws {
        let lines = try Self.output.get()
        #expect(lines.contains("text nginx.service=running removed.service=failed"), "\(lines)")
        #expect(lines.contains("json nginx.service=running"), "\(lines)")
    }

    @Test func installedServicesThatAreNotLoadedAreListedAsStopped() throws {
        let lines = try Self.output.get()
        #expect(
            lines.contains(
                "installed backup.service=stopped nginx.service=running old.service=other(\"masked\") removed.service=failed"),
            "\(lines)")
    }
}
