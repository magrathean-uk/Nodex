import Foundation
import NodexCore
import Testing

/// The licences of the shipped code ask for their notices in every copy, so the app carries them and shows them.
struct ThirdPartyNoticesTests {
    private static let bundled = [
        "NOTICE", "docs/legal/third-party-notices.md", "Packages/swift-nio-ssh/LICENSE.txt",
    ]

    private typealias Objects = [String: [String: Any]]

    /// The objects of the Xcode project, by identifier.
    private func projectObjects() throws -> Objects {
        let data = try Data(contentsOf: SourceHarness.repoFile("Nodex.xcodeproj/project.pbxproj"))
        let project = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return try #require(project["objects"] as? Objects)
    }

    /// The identifier of the one resources phase of a target.
    private func resourcesPhase(of target: String, in objects: Objects) throws -> String {
        let found = objects.values.filter { $0["isa"] as? String == "PBXNativeTarget" && $0["name"] as? String == target }
        try #require(found.count == 1, "expected one target named \(target)")
        let phases = try #require(found[0]["buildPhases"] as? [String])
            .filter { objects[$0]?["isa"] as? String == "PBXResourcesBuildPhase" }
        try #require(phases.count == 1, "expected one resources phase in \(target)")
        return phases[0]
    }

    /// The build files of a resources phase, by the path of the file that each one copies.
    private func buildFiles(inPhase phase: String, of objects: Objects) throws -> [String: String] {
        var byPath: [String: String] = [:]
        for buildFile in try #require(objects[phase]?["files"] as? [String]) {
            guard let reference = objects[buildFile]?["fileRef"] as? String,
                let path = objects[reference]?["path"] as? String
            else { continue }
            byPath[path] = buildFile
        }
        return byPath
    }

    @Test(arguments: bundled)
    func theAppBundleHoldsTheFile(path: String) throws {
        let objects = try projectObjects()
        let app = try resourcesPhase(of: "Nodex", in: objects)
        #expect(try buildFiles(inPhase: app, of: objects)[path] != nil, "\(path) is not a resource of the app")
    }
}
