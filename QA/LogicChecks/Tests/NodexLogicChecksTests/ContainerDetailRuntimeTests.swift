import Foundation
import Testing

/// What the container detail shows, from the app's own declarations: one look through the list per pass, and the
/// statistics as the parser hands them to the app.
struct ContainerDetailRuntimeTests {
    private func run(_ scenario: String) throws -> [String] {
        func cut(_ start: String, _ path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let models = "Nodex/Models/Models.swift"
        let detail = "Nodex/UI/Screens/Docker/DockerContainerDetailView.swift"
        let program = """
            import NodexCore

            """ + (try [
                cut("enum DockerContainerStatus", models), cut("struct DockerContainer: ", models),
                cut("struct DockerContainerStats: ", models), cut("struct ContainerDetailPresentation {", detail),
                "enum Parsers {\n" + cut("static func parseDockerStats(", "Nodex/Services/SSH/Parsers/Parsers.swift") + "\n}",
                "enum Demo {\n" + cut("func demoStats(", "Nodex/App/AppViewModel+Docker.swift")
                    .replacingOccurrences(of: "func demoStats(", with: "static func demoStats(") + "\n}",
            ].joined(separator: "\n\n")) + "\n" + scenario
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    @Test(.timeLimit(.minutes(5)))
    func onePassLooksThroughTheListOnce() throws {
        let lines = try run(#"""
            func container(_ number: Int, state: DockerContainerStatus = .running) -> DockerContainer {
                DockerContainer(
                    id: "id-\(number)", shortID: "s-\(number)", name: "c\(number)", image: "", imageID: "", status: state,
                    statusString: "", ports: [], composeProject: nil, composeService: nil, podName: nil, createdAt: "",
                    command: "")
            }
            /// Counts how often the list is walked and how many rows are compared.
            final class Count { var passes = 0, rows = 0 }
            struct List: Sequence {
                let rows: [DockerContainer]
                let count: Count
                func makeIterator() -> AnyIterator<DockerContainer> {
                    count.passes += 1
                    var inner = rows.makeIterator()
                    return AnyIterator {
                        let next = inner.next()
                        if next != nil { count.rows += 1 }
                        return next
                    }
                }
            }
            let here = UUID(), other = UUID()
            func reading(_ id: String, cpu: Double?) -> DockerContainerStats {
                DockerContainerStats(
                    id: id, name: id, cpuPercent: cpu, memPercent: nil, netRxBytes: nil, netTxBytes: nil, pids: nil)
            }
            let stats = ["id-0": reading("id-0", cpu: 1), "s-99": reading("s-99", cpu: 2)]
            func show(_ label: String, _ number: Int, selected: UUID = here, rows: [DockerContainer]? = nil, stats: [String: DockerContainerStats] = stats) {
                let count = Count()
                let shown = ContainerDetailPresentation(
                    initial: container(number, state: .exited), boundServerID: here, selectedServerID: selected,
                    listed: List(rows: rows ?? (0..<100).map { container($0) }, count: count), stats: stats)
                print(label, count.passes, count.rows, shown.container.name, shown.container.isRunning, shown.binding,
                    shown.stats?.cpuPercent.map { "\($0)" } ?? "none")
            }
            show("first", 0)
            show("last", 99)
            show("absent", 100)
            show("switched", 0, selected: other, rows: [container(7)])
            // Created again under its old name: another container, with statistics of its own.
            let again = DockerContainer(
                id: "id-new", shortID: "s-new", name: "c5", image: "", imageID: "", status: .running, statusString: "",
                ports: [], composeProject: nil, composeService: nil, podName: nil, createdAt: "", command: "")
            show("recreated", 5, rows: [again], stats: ["id-new": reading("id-new", cpu: 9), "s-new": reading("s-new", cpu: 9)])
            show("again", 0, rows: [container(1), container(0, state: .restarting)])
            """#)
        #expect(lines.contains("first 1 1 c0 true live 1.0"), "\(lines)")
        #expect(lines.contains("last 1 100 c99 true live 2.0"), "the statistics may use the short ID: \(lines)")
        #expect(lines.contains("absent 1 100 c100 false gone none"), "the container as it was opened: \(lines)")
        #expect(lines.contains("switched 1 1 c0 false serverChanged 1.0"), "\(lines)")
        #expect(lines.contains("recreated 1 1 c5 false gone none"), "it is not the one that was opened: \(lines)")
        #expect(lines.contains("again 1 2 c0 false live 1.0"), "the state of the new list: \(lines)")
    }

    /// The body takes one presentation, and an action one of its own when it is tapped.
    @Test func theScreenResolvesTheContainerOncePerPassAndAgainForAnAction() throws {
        let code = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/UI/Screens/Docker/DockerContainerDetailView.swift"))
        #expect(code.components(separatedBy: "viewModel.dockerContainers").count == 2, "the presentation reads the list")
        let body = SourceScan.block(after: "var body: some View", in: code)
        #expect(body.contains("let shown = current"))
        #expect(body.components(separatedBy: "current").count == 2, "one presentation per body evaluation")
        // The route and the target of an action, the look after it, and the check of a Shortcut.
        #expect(code.components(separatedBy: "current.container").count == 5)
    }

    /// The four readings that no screen shows are left out; all others arrive as before, and nil stays apart from 0.
    @Test(.timeLimit(.minutes(5)))
    func theStatisticsOnScreenKeepTheirValues() throws {
        let lines = try run(#"""
            func show(_ label: String, _ rows: [DockerContainerStats]) {
                func text<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "nil" }
                for row in rows {
                    print(label, row.id, row.name, text(row.cpuPercent), text(row.memPercent0to100), text(row.netRxBytes),
                        text(row.netTxBytes), text(row.pids))
                }
            }
            show("docker", Parsers.parseDockerStats(raw: #"{"BlockIO":"1.55MB / 21MB","CPUPerc":"0.50%","ID":"a","MemPerc":"120%","MemUsage":"1MiB / 2MiB","Name":"web","NetIO":"2kB / 777B","PIDs":"3"}"#))
            show("podman", Parsers.parseDockerStats(raw: #"{"ContainerID":"b","Name":"db","CPU":1.25,"MemUsage":1,"MemLimit":2,"MemPerc":50.5,"Network":{"eth0":{"RxBytes":1000,"TxBytes":2000}},"BlockInput":7,"BlockOutput":8,"PIDs":4}"#))
            show("zero", Parsers.parseDockerStats(raw: #"{"BlockIO":"0B / 0B","CPUPerc":"0.00%","ID":"c","MemPerc":"0.00%","MemUsage":"0B / 0B","Name":"idle","NetIO":"0B / 0B","PIDs":"0"}"#))
            show("missing", Parsers.parseDockerStats(raw: #"{"BlockIO":"--","CPUPerc":"--","ID":"d","MemPerc":"--","MemUsage":"-- / --","Name":"gone","NetIO":"--","PIDs":"--"}"#))
            show("demo", [Demo.demoStats("d1", "nginx", cpu: 0.5, memoryMiB: 64, limitMiB: 512, receivedKiB: 100, sentKiB: 50, pids: 3)])
            """#)
        #expect(lines.contains("docker a web 0.5 100.0 2000 777 3"), "\(lines)")
        #expect(lines.contains("podman b db 1.25 50.5 1000 2000 4"), "\(lines)")
        #expect(lines.contains("zero c idle 0.0 0.0 0 0 0"), "\(lines)")
        #expect(lines.contains("missing d gone nil nil nil nil nil"), "\(lines)")
        #expect(lines.contains("demo d1 nginx 0.5 12.5 102400 51200 3"), "\(lines)")
    }
}
