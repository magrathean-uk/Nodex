import XCTest

@testable import NodexCore

final class LinuxDistroDetectionTests: XCTestCase {
    private func family(_ osRelease: String) -> LinuxDistroFamily? {
        LinuxDistroDetection.detect(osRelease: osRelease).family
    }

    func testKnownIdentifiersMapToTheirFamily() {
        XCTAssertEqual(family("NAME=\"Ubuntu\"\nID=ubuntu\nID_LIKE=debian\n"), .debian)
        XCTAssertEqual(family("NAME='Rocky Linux'\nID=\"rocky\"\nID_LIKE=\"rhel centos fedora\"\n"), .rhel)
        XCTAssertEqual(family("ID=\"opensuse-tumbleweed\"\nID_LIKE=\"opensuse suse\"\n"), .opensuse)
        XCTAssertEqual(family("ID=\"sles\"\nID_LIKE=\"suse\"\n"), .suse)
        XCTAssertEqual(family("ID=manjaro\nID_LIKE=arch\n"), .arch)
    }

    func testRelativesAreTriedInTheirOrder() {
        XCTAssertEqual(family("ID=\"amzn\"\nID_LIKE=\"centos rhel fedora\"\n"), .rhel)
        XCTAssertEqual(family("ID=linuxmint\nID_LIKE=\"ubuntu debian\"\n"), .debian)
        XCTAssertEqual(family("ID=endeavouros\nID_LIKE=arch\n"), .arch)
    }

    func testUnlistedDistributionKeepsItsName() {
        let alpine = LinuxDistroDetection.detect(
            osRelease: "NAME=\"Alpine Linux\"\nID=alpine\nHOME_URL=\"https://example.com/\"\n")
        XCTAssertNil(alpine.family)
        XCTAssertEqual(alpine.name, "Alpine Linux")
    }

    /// "arch" is in "search", "pop" in "popular": only whole identifiers count.
    func testOtherTextInTheFileNamesNoFamily() {
        let void = LinuxDistroDetection.detect(
            osRelease: "NAME=\"Void\"\nID=\"void\"\nBUG_REPORT_URL=\"https://example.com/search?popular=debian\"\n")
        XCTAssertNil(void.family)
        XCTAssertEqual(void.name, "Void")
    }

    func testUnreadableOrHostileFileIsSafeToShow() {
        XCTAssertEqual(LinuxDistroDetection.detect(osRelease: ""), LinuxDistroDetection(family: nil, name: nil))
        XCTAssertEqual(LinuxDistroDetection.detect(osRelease: "=\n==\nID\nNAME=\"\"\n").name, nil)
        let hostile = LinuxDistroDetection.detect(
            osRelease: "NAME=\"\u{1B}[31m\u{202E}" + String(repeating: "x", count: 500) + "\"\n")
        XCTAssertEqual(hostile.name?.count, 40)
        XCTAssertEqual(hostile.name?.hasPrefix("[31mx"), true)
    }
}
