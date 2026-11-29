import Testing
@testable import NodexCore

struct DockerContainerListParserTests {
    @Test func dockerFixtureParses() throws {
        let rows = DockerOutputParser.containers(raw: try DockerFixture.load("docker-ps.jsonl"))
        let row = try #require(rows.first)
        #expect(row.id == "dc6c9c4cc261")
        #expect(row.name == "nx-d")
        #expect(row.image == "alpine")
        #expect(row.state == "running")
        #expect(row.statusString == "Up 10 seconds")
        #expect(row.composeProject == "demo")
        #expect(row.composeService == "web")
        #expect(row.podName == nil)
        #expect(row.createdAt == "2026-11-29 04:42:07 +0000 GMT")
    }

    @Test func podmanFixtureParses() throws {
        let rows = DockerOutputParser.containers(raw: try DockerFixture.load("podman-ps.jsonl"))
        let row = try #require(rows.first)
        #expect(row.id == "22b48294473b261de82fecd145eab043ac117edbe3e63c40667cee9bc63263ad")
        #expect(row.name == "nx-a")
        #expect(row.image == "docker.io/library/alpine:latest")
        #expect(row.imageID.hasPrefix("abbc135a7d39"))
        #expect(row.state == "running")
        #expect(row.composeProject == "demo")
        #expect(row.composeService == "web")
        #expect(row.podName == nil)   // Podman prints "PodName":"" outside a pod
        #expect(row.command == "sh -c wget -q -O /dev/null http://example.com; sleep 120")
        #expect(row.createdAt == "2026-11-29T04:41:54.598080506Z")
    }

    @Test func keyShapesBeyondTheFixtures() {
        // Hand-written variants of the field shapes, not captured output.
        let raw = """
        {"Id":"abc","Names":["/web","alias"],"Labels":{"io.podman.compose.project":"p","io.podman.compose.service":"s"},"State":"Exited"}
        {"ID":"def","Names":"/db","Labels":"a=b,com.docker.compose.project=q=r","PodName":"pod1"}
        """
        let rows = DockerOutputParser.containers(raw: raw)
        #expect(rows.map(\.id) == ["abc", "def"])
        #expect(rows.map(\.name) == ["web", "db"])
        #expect(rows[0].composeProject == "p")
        #expect(rows[0].composeService == "s")
        #expect(rows[0].state == "exited")
        #expect(rows[1].composeProject == "q=r")
        #expect(rows[1].podName == "pod1")
    }
}
