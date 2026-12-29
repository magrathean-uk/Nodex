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
            "static func parseServices(allRaw", "static func parseServices(from", "static func addingInstalledServices(",
            "static func parseServiceLines(", "static func serviceState(", "static func splitSections(",
        ].map { try decl($0, in: parsers) }
        // The JSON parser counts its calls. Without the line below in it the count stays 0, which fails the tests.
        let jsonStart = "static func parseServicesJSON(_ raw: String) -> [ServiceInfo]? {"
        let jsonParser = try decl(jsonStart, in: parsers)
            .replacingOccurrences(of: jsonStart, with: jsonStart + "\n        jsonReads += 1")
        let types = try ["enum ServiceState:", "struct ServiceInfo:"].map { try decl($0, in: "Nodex/Models/Models.swift") }
        let program = """
            import Foundation
            import NodexCore
            \(types.joined(separator: "\n\n"))
            \(try decl("private struct SystemdUnit: Codable {", in: parsers))
            \(try decl("struct SectionedSSHOutput", in: parsers))
            enum Parsers {
            static var jsonReads = 0
            \(members.joined(separator: "\n\n"))
            \(jsonParser)
            }
            struct Store {
            \(try decl("func parseServiceListing(", in: "Nodex/Models/Stores/Stores.swift"))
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

        /// Every field in the order returned, after the number of times the text was read as JSON.
        func showAll(_ label: String, _ parse: () throws -> [ServiceInfo]) {
            Parsers.jsonReads = 0
            let rows: [String]
            do {
                rows = try parse().map {
                    "\($0.id),\($0.name),\($0.description),\($0.loadState),\($0.activeState),\($0.subState),\($0.state)"
                }
            } catch {
                rows = ["error"]
            }
            print(([label, "\(Parsers.jsonReads)"] + rows).joined(separator: "|"))
        }
        let units = """
            web.service loaded active running Old line
            ● db.service loaded failed failed Database
            * app.service loaded active exited App job
            web.service loaded active running Web server
            """
        let failed = "● web.service loaded active running Web server"
        let unitsJSON = "[{\"unit\":\"web.service\",\"load\":\"loaded\",\"active\":\"active\",\"sub\":\"running\",\"description\":\"Web\"},"
            + "{\"name\":\"app.service\",\"load_state\":\"loaded\",\"active_state\":\"inactive\",\"sub_state\":\"dead\"},"
            + "{\"unit\":\"web.service\",\"load\":\"loaded\",\"active\":\"failed\",\"sub\":\"failed\"}]"
        showAll("empty JSON") { Parsers.parseServices(allRaw: " [] ", failedRaw: failed) }
        showAll("JSON order") { Parsers.parseServices(allRaw: unitsJSON, failedRaw: failed) }
        showAll("text") { Parsers.parseServices(allRaw: units) }
        showAll("one argument") { Parsers.parseServices(from: failed) }
        showAll("text and failed") { Parsers.parseServices(allRaw: units, failedRaw: failed) }
        showAll("failed only") { Parsers.parseServices(allRaw: "", failedRaw: failed) }
        showAll("cut JSON") { Parsers.parseServices(allRaw: "[{\"unit\":\"web.service\"") }
        showAll("cut JSON and failed") { Parsers.parseServices(allRaw: "[{\"unit\":", failedRaw: failed) }
        showAll("JSON object") { Parsers.parseServices(allRaw: "{\"unit\":\"web.service\"}") }
        showAll("no input") { Parsers.parseServices(allRaw: "", failedRaw: "") }

        let installed = "[SERVICES_INSTALLED]\nbackup.service disabled enabled\n"
        showAll("listing without end") { try Store().parseServiceListing("[SERVICES]\n\(failed)\n\(installed)") }
        showAll("listing empty") { try Store().parseServiceListing("[SERVICES]\n[]\n[SERVICES_END]\n") }
        showAll("listing installed only") { try Store().parseServiceListing("[SERVICES]\n[]\n\(installed)[SERVICES_END]\n") }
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

    static let answers: [String] = [
        "empty JSON|1",
        """
        JSON order|1|web.service,web.service,Web,loaded,active,running,running\
        |app.service,app.service,,loaded,inactive,dead,stopped\
        |web.service,web.service,,loaded,failed,failed,failed
        """,
        """
        text|1|app.service,app.service,App job,loaded,active,exited,other("exited")\
        |db.service,db.service,Database,loaded,failed,failed,failed\
        |web.service,web.service,Web server,loaded,active,running,running
        """,
        "one argument|1|web.service,web.service,Web server,loaded,active,running,running",
        """
        text and failed|1|app.service,app.service,App job,loaded,active,exited,other("exited")\
        |db.service,db.service,Database,loaded,failed,failed,failed\
        |web.service,web.service,Web server,loaded,active,running,failed
        """,
        "failed only|1|web.service,web.service,Web server,loaded,active,running,failed",
        "cut JSON|1",
        "cut JSON and failed|1|web.service,web.service,Web server,loaded,active,running,failed",
        "JSON object|1",
        "no input|1",
    ]

    /// All fields and the order of every kind of answer. The number is how often the text was read as JSON: once,
    /// also when no unit was found, because a second attempt cannot end differently.
    @Test(arguments: answers)
    func everyAnswerIsReadAsJSONOnce(expected: String) throws {
        let lines = try Self.output.get()
        #expect(lines.contains(expected), "\(lines)")
    }

    /// Without its end marker the listing failed. That must not look like a server with no services.
    @Test(arguments: [
        "listing without end|0|error",
        "listing empty|1",
        "listing installed only|1|backup.service,backup.service,Installed, not loaded,not loaded,inactive,dead,stopped",
    ])
    func aListingWithoutItsEndIsAFailedRead(expected: String) throws {
        let lines = try Self.output.get()
        #expect(lines.contains(expected), "\(lines)")
    }
}
