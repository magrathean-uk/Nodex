import Foundation
import Testing

@testable import NodexCore

/// The rows are hand-written from each runtime's field names, not captured output.
struct ContainerEventsParserTests {
    @Test func dockerEvent() throws {
        let raw = #"{"status":"die","id":"abc","from":"nginx:1","Type":"container","Action":"die","Actor":{"ID":"abc","Attributes":{"exitCode":"137","image":"nginx:1","name":"web"}},"time":1795927314,"timeNano":1795927314123456789}"#
        let event = try #require(DockerOutputParser.events(raw: raw).first)
        #expect(event.action == "die")
        #expect(event.actorName == "web")
        #expect(event.detail == "exitCode=137 • image=nginx:1")
        #expect(abs(event.timestamp.timeIntervalSince1970 - 1_795_927_314.123) < 0.01)
    }

    @Test func podman4EventKeepsItsOwnTime() throws {
        let raw = #"{"ContainerExitCode":1,"ID":"22b48294473b261de82f","Image":"alpine:latest","Name":"nx-a","Status":"died","Time":"2026-11-29T05:41:54.598080506+01:00","Type":"container","Attributes":{"app":"demo"}}"#
        let event = try #require(DockerOutputParser.events(raw: raw).first)
        #expect(event.action == "died")
        #expect(event.actorName == "nx-a")
        #expect(event.detail == "exitCode=1 • image=alpine:latest")
        let expected = try #require(ISO8601DateFormatter().date(from: "2026-11-29T04:41:54Z"))
        #expect(abs(event.timestamp.timeIntervalSince(expected) - 0.598) < 0.01)
    }

    @Test func podman5Event() throws {
        let raw = #"{"Name":"nx-a","Status":"start","ID":"22b4","Image":"alpine:latest","Type":"container","time":1795927314,"timeNano":1795927314598080506,"Attributes":{}}"#
        let event = try #require(DockerOutputParser.events(raw: raw).first)
        #expect(event.action == "start")
        #expect(event.actorName == "nx-a")
        #expect(abs(event.timestamp.timeIntervalSince1970 - 1_795_927_314.598) < 0.01)
    }

    @Test func eventsWithoutAReadableTimeAreDroppedAndTheRestIsNewestFirst() {
        let raw = """
            {"Name":"none","Status":"start"}
            {"Name":"junk","Status":"start","Time":"yesterday"}
            {"Name":"old","Status":"start","Time":"2026-11-29T04:41:54Z"}
            {"Name":"new","Status":"stop","Time":"2026-11-29T05:41:54Z"}
            """
        #expect(DockerOutputParser.events(raw: raw).map(\.actorName) == ["new", "old"])
    }
}
