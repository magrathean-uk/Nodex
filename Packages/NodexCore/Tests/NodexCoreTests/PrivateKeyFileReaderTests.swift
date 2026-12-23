import XCTest

@testable import NodexCore

final class PrivateKeyFileReaderTests: XCTestCase {
    private func file(bytes: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-key-\(UUID().uuidString)")
        try Data(repeating: 65, count: bytes).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReadsAFileUpToTheLimit() throws {
        XCTAssertEqual(try PrivateKeyFileReader.read(from: file(bytes: 0)).count, 0)
        XCTAssertEqual(try PrivateKeyFileReader.read(from: file(bytes: 64 * 1024)).count, 64 * 1024)
    }

    func testRefusesALargerFile() throws {
        let url = try file(bytes: 64 * 1024 + 1)
        XCTAssertThrowsError(try PrivateKeyFileReader.read(from: url)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadTooLarge)
        }
    }

    /// A device reports a size of 0 and never ends: only a limit on the bytes read stops it.
    func testAFileWithoutASizeIsLimitedToo() {
        XCTAssertThrowsError(try PrivateKeyFileReader.read(from: URL(fileURLWithPath: "/dev/zero")))
    }
}
