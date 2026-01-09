import XCTest
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
@testable import Nodex

final class SSHTimeoutCompletionTests: XCTestCase {
    func testTimeoutCompletionDoesNotDoubleComplete() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { try? group.syncShutdownGracefully() }

        let eventLoop = group.next()
        let promise = eventLoop.makePromise(of: String.self)
        let gate = PromiseCompletionGate()

        let resultBox = NIOLockedValueBox<Result<String, Error>?>(nil)
        let completionCount = NIOLockedValueBox(0)

        let promiseExpectation = XCTestExpectation(description: "promise completed")
        promise.futureResult.whenComplete { result in
            resultBox.withLockedValue { $0 = result }
            completionCount.withLockedValue { $0 += 1 }
            promiseExpectation.fulfill()
        }

        let tasksExpectation = XCTestExpectation(description: "both tasks ran")
        tasksExpectation.expectedFulfillmentCount = 2

        eventLoop.scheduleTask(in: .milliseconds(10)) {
            let didComplete = gate.tryComplete()
            if didComplete {
                promise.fail(SSHError.timeout)
            }
            tasksExpectation.fulfill()
        }

        eventLoop.scheduleTask(in: .milliseconds(20)) {
            let didComplete = gate.tryComplete()
            if didComplete {
                promise.succeed("late-success")
            }
            tasksExpectation.fulfill()
        }

        await fulfillment(of: [promiseExpectation, tasksExpectation], timeout: 1.0)

        let completions = completionCount.withLockedValue { $0 }
        XCTAssertEqual(completions, 1)

        let result = resultBox.withLockedValue { $0 }
        guard case .failure(let error) = result else {
            XCTFail("Expected timeout failure, got \(String(describing: result))")
            return
        }
        guard case SSHError.timeout = error else {
            XCTFail("Expected timeout, got \(error)")
            return
        }
    }
}
