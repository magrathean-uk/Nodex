import Foundation
import Testing
@testable import NodexCore

struct MemoryBreakdownTests {
    private let gib: Int64 = 1024 * 1024 * 1024
    private let mib: Int64 = 1024 * 1024

    @Test
    func cacheLargerThanAvailableStillSumsToTotal() throws {
        let b = try #require(MemoryBreakdown(total: 8 * gib, available: 1 * gib, free: 512 * mib, buffers: 100 * mib, cached: 3 * gib))
        #expect(b.usedBytes == 7 * gib)
        #expect(b.ringBytes.map(\.bytes).reduce(0, +) == b.totalBytes)
        #expect(b.ringBytes.allSatisfy { $0.bytes >= 0 })
    }

    @Test
    func demoExampleAgreesWithPercentage() throws {
        let total = 8 * gib
        let b = try #require(MemoryBreakdown(total: total, available: total - 4 * gib, free: 4 * gib - 100 * mib, buffers: 100 * mib, cached: 500 * mib))
        #expect(b.usedBytes == 4 * gib)
        #expect(abs(b.usedPercent - 50) < 0.0001)
    }

    @Test
    func missingAvailableFallsBackToFreeBuffersCache() throws {
        let b = try #require(MemoryBreakdown(total: 1000, available: nil, free: 100, buffers: 50, cached: 150))
        #expect(b.availableBytes == 300)
        #expect(b.usedBytes == 700)
    }

    @Test
    func availableAboveTotalIsClamped() throws {
        let b = try #require(MemoryBreakdown(total: 1000, available: 5000, free: 0, buffers: 0, cached: 0))
        #expect(b.usedBytes == 0)
        #expect(b.availableBytes == 1000)
    }

    @Test
    func unknownTotalIsUnavailableAndZeroUseIsNot() {
        #expect(MemoryBreakdown(total: 0, available: 0, free: 0, buffers: 0, cached: 0) == nil)
        let idle = MemoryBreakdown(total: 1000, available: 1000, free: 1000, buffers: 0, cached: 0)
        #expect(idle?.usedBytes == 0)
        #expect(idle?.usedPercent == 0)
    }

    @Test
    func olderObservationCannotReplaceNewer() {
        let now = Date()
        #expect(PublicationOrder.mayPublish(observedAt: now, newestPublished: nil))
        #expect(PublicationOrder.mayPublish(observedAt: now, newestPublished: now - 5))
        #expect(!PublicationOrder.mayPublish(observedAt: now - 5, newestPublished: now))
        #expect(!PublicationOrder.mayPublish(observedAt: now, newestPublished: now, now: now))
        #expect(!PublicationOrder.mayPublish(observedAt: now - 5, newestPublished: now, now: now + 1))
    }

    /// The clock went back ten minutes: the reading made now is the newest, whatever the last one was dated.
    @Test
    func aPublishedTimeStillToComeHoldsNothingBack() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(PublicationOrder.mayPublish(observedAt: now, newestPublished: now + 600, now: now + 1))
        #expect(PublicationOrder.mayPublish(observedAt: now + 10, newestPublished: now, now: now + 11))
    }
}
