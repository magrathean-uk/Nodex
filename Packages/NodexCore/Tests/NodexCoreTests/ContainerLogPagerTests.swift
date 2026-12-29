import Foundation
import Testing

@testable import NodexCore

/// Paging through a container's log, against a synthetic log and a clock that the test moves.
struct ContainerLogPagerTests {
    /// Five minutes before midnight in UTC.
    private let evening = Date(timeIntervalSince1970: 1_799_970_900)

    private struct Line: Equatable {
        /// Microseconds since 1970, because the times of a log are finer than a `Date`.
        var time: Int64
        var number: Int

        var text: String {
            let formatter = ISO8601DateFormatter()
            let whole = formatter.string(from: Date(timeIntervalSince1970: Double(time / 1_000_000)))
            return whole.dropLast() + String(format: ".%06d000Z", time % 1_000_000) + " line \(number)"
        }
    }

    private func micros(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1_000_000).rounded()) }

    /// What the server prints for a read at `now`: the newest lines of the window, both ends included.
    private func answer(_ read: ContainerLogPager.Read, log: [Line], now: Date) -> [Line] {
        let end = micros(read.windowEnd ?? now)
        let start = end - Int64(read.minutes) * 60_000_000
        return Array(log.filter { $0.time >= start && $0.time <= end }.suffix(ContainerLogPager.requestedLines))
    }

    /// Loads a page and returns the numbers of the lines it shows.
    private func load(
        _ pager: inout ContainerLogPager, log: [Line], minutes: Int = 30, at now: Date, answeredAfter wait: TimeInterval = 0
    ) -> [Int] {
        let read = pager.begin(minutes: minutes, search: nil, at: now)
        let lines = answer(read, log: log, now: now.addingTimeInterval(wait))
        pager.finish(lines.map(\.text).joined(separator: "\n"), at: now.addingTimeInterval(wait))
        let shown = pager.page?.text.split(separator: "\n") ?? []
        return shown.compactMap { $0.split(separator: " ").last.flatMap { Int($0) } }
    }

    /// Goes back from the newest line until `count` pages were read, and collects every line.
    private func numbersReached(in log: [Line], from now: Date, pages count: Int) -> (numbers: Set<Int>, cuts: [ContainerLogPager.Cut?]) {
        var pager = ContainerLogPager()
        var numbers = Set(load(&pager, log: log, at: now))
        var cuts = [pager.cut]
        for _ in 1..<count {
            pager.showOlder()
            numbers.formUnion(load(&pager, log: log, at: now))
            cuts.append(pager.cut)
        }
        return (numbers, cuts)
    }

    /// The user looks at the page for an hour, across midnight, before choosing Older.
    @Test func olderStartsAtTheReadOnScreenAndNotAtTheClock() throws {
        var pager = ContainerLogPager()
        _ = pager.begin(minutes: 30, search: nil, at: evening)
        pager.finish("", at: evening.addingTimeInterval(2))
        let shown = try #require(pager.read)
        #expect(shown.end == evening.addingTimeInterval(2), "the lines go up to the answer, not to the question")

        pager.showOlder()
        let later = evening.addingTimeInterval(3_600)
        let older = pager.begin(minutes: 30, search: nil, at: later)
        #expect(older.windowEnd == shown.start && older.end == shown.start)
        #expect(older.start == shown.start.addingTimeInterval(-1_800))
        #expect(!pager.isLatest)
        pager.finish("", at: later)
        #expect(pager.read?.end == shown.start, "the answer does not move a window with an end")

        // Newer goes back over the same page, on to the ones after it, and ends at the latest.
        pager.showNewer(minutes: 30, now: later)
        #expect(pager.begin(minutes: 30, search: nil, at: later).windowEnd == shown.end)
        pager.showNewer(minutes: 30, now: later)
        #expect(pager.begin(minutes: 30, search: nil, at: later).windowEnd == shown.end.addingTimeInterval(1_800))
        pager.showNewer(minutes: 30, now: later)
        #expect(pager.isLatest)
    }

    @Test func aFailedReadLeadsToTheWindowBeforeTheOneItNames() throws {
        var pager = ContainerLogPager()
        _ = pager.begin(minutes: 60, search: "error", at: evening)
        pager.finish(nil, at: evening.addingTimeInterval(30))
        #expect(pager.page == nil && pager.cut == nil)
        let failed = try #require(pager.read)
        pager.showOlder()
        // The window was changed meanwhile: the new one still ends where the shown one begins.
        let older = pager.begin(minutes: 90, search: "error", at: evening.addingTimeInterval(4_000))
        #expect(older.windowEnd == failed.start)
        #expect(older.start == failed.start.addingTimeInterval(-5_400))
        // A failed older read is tried again for the same window.
        pager.finish(nil, at: evening.addingTimeInterval(4_030))
        #expect(pager.begin(minutes: 90, search: "error", at: evening.addingTimeInterval(5_000)).windowEnd == failed.start)
    }

    /// 1,001 lines in the window: the first of them was skipped before.
    @Test func theLineBeforeAFullPageIsOnTheNextOne() {
        let first = micros(evening) - 1_200_000_000
        let log = (0..<1_001).map { Line(time: first + Int64($0) * 1_000_000, number: $0) }
        var pager = ContainerLogPager()
        #expect(load(&pager, log: log, at: evening) == Array(1...1_000))
        #expect(pager.cut == .continues)
        #expect(pager.start.map(micros) == log[1].time, "the label begins at the oldest line shown")
        pager.showOlder()
        #expect(load(&pager, log: log, at: evening.addingTimeInterval(900)) == [0, 1], "the line at the edge is read again")
        #expect(pager.cut == nil)
    }

    /// 1,000 lines fill a page and leave nothing out, so Older goes to the window before.
    @Test func aPageThatIsJustFullIsNotCut() {
        let first = micros(evening) - 1_200_000_000
        let log = (0..<1_000).map { Line(time: first + Int64($0) * 1_000_000, number: $0) }
        var pager = ContainerLogPager()
        #expect(load(&pager, log: log, at: evening) == Array(0..<1_000))
        #expect(pager.cut == nil)
        #expect(pager.start == evening.addingTimeInterval(-1_800))
        pager.showOlder()
        #expect(pager.begin(minutes: 30, search: nil, at: evening).windowEnd == evening.addingTimeInterval(-1_800))
    }

    /// The server's clock is ahead: its newest lines are later than "now" here, and Older still goes on right there.
    @Test func aServerClockThatIsAheadLeavesNoGap() {
        let ahead = evening.addingTimeInterval(10)
        let log = (0..<2_500).map { Line(time: micros(ahead) - 1_000_000 + Int64($0) * 400, number: $0) }
        var pager = ContainerLogPager()
        var reached: Set<Int> = []
        for page in 0..<4 {
            if page > 0 { pager.showOlder() }
            let read = pager.begin(minutes: 30, search: nil, at: evening)
            let lines = answer(read, log: log, now: ahead)
            pager.finish(lines.map(\.text).joined(separator: "\n"), at: evening)
            reached.formUnion(lines.map(\.number))
        }
        #expect(reached.count == 2_500)
    }

    /// Far back with a long window, then Newer with a short one: the next page still begins where this one ends.
    @Test func newerStaysContiguousAfterTheWindowWasChanged() throws {
        var pager = ContainerLogPager()
        for _ in 0..<2 {
            _ = pager.begin(minutes: 720, search: nil, at: evening)
            pager.finish("", at: evening)
            pager.showOlder()
        }
        _ = pager.begin(minutes: 720, search: nil, at: evening)
        pager.finish("", at: evening)
        var end = try #require(pager.read?.end)
        #expect(end == evening.addingTimeInterval(-1_440 * 60))
        for minutes in [30, 60, 720, 720] {
            pager.showNewer(minutes: minutes, now: evening.addingTimeInterval(60))
            let read = pager.begin(minutes: minutes, search: nil, at: evening.addingTimeInterval(60))
            pager.finish("", at: evening.addingTimeInterval(60))
            #expect(read.start <= end && read.end > end, "\(minutes) minutes")
            end = read.end
        }
        #expect(end == evening, "the pages passed on the way back are met again")
    }

    /// Lines a few microseconds apart, and several with one time, on both sides of a page's edge.
    @Test func everyLineIsReachedAlsoWithEqualTimes() {
        let first = micros(evening) - 60_000_000
        let dense = (0..<3_500).map { Line(time: first + Int64($0) * 7, number: $0) }
        #expect(numbersReached(in: dense, from: evening, pages: 6).numbers.count == 3_500)

        let equal = (0..<2_400).map { Line(time: first + Int64($0 / 600) * 1_000_000 + 123_456, number: $0) }
        let result = numbersReached(in: equal, from: evening, pages: 7)
        #expect(result.numbers.count == 2_400)
        #expect(!result.cuts.contains(.skips))
    }

    /// More lines at one time than a page holds cannot all be reached: the screen says so and gets past them.
    @Test func aTimeThatFillsAPageIsNamedAndPassed() {
        let first = micros(evening) - 60_000_000
        var log = [Line(time: first - 5_000, number: -1)]
        log += (0..<1_500).map { Line(time: first, number: $0) }
        let result = numbersReached(in: log, from: evening, pages: 3)
        #expect(result.cuts == [.continues, .skips, nil])
        #expect(result.numbers.contains(-1))
    }

    @Test func podmanTimesAndErrorsAmongTheLinesAreRead() throws {
        let page = ContainerLogPage(
            raw: "Error: something\n2027-01-15T01:02:03.5+01:00 a\n2027-01-15T00:02:04Z b\n", limit: 3)
        #expect(!page.isCut)
        #expect(try #require(page.oldest).timeIntervalSince1970 == 1_799_971_323.5)
        let unreadable = ContainerLogPage(raw: "a\nb\nc", limit: 2)
        #expect(unreadable.isCut && unreadable.oldest == nil && unreadable.text == "b\nc")
    }
}
