import Testing

@testable import NodexCore

struct RefreshWorkPolicyTests {
    @Test func gatePublishesOnlyChanges() {
        var gate = PublishGate<[String]>()
        let first = gate.shouldPublish(["a"])
        let repeated = gate.shouldPublish(["a"])
        let changed = gate.shouldPublish(["a", "b"])
        gate.reset()
        let afterReset = gate.shouldPublish(["a", "b"])
        #expect(first && !repeated && changed && afterReset)
        #expect(gate.publishCount == 3)
    }

    @Test func memoRecomputesOnlyForNewInput() {
        let memo = InputMemo<[InterfaceOrderKey], [String]>()
        let keys = [InterfaceOrderKey(name: "eth0", isDefaultRoute: false), .init(name: "eth1", isDefaultRoute: true)]
        #expect(memo.value(for: keys, compute: InterfaceOrderPolicy.orderedNames) == ["eth1", "eth0"])
        _ = memo.value(for: keys, compute: InterfaceOrderPolicy.orderedNames)
        #expect(memo.computeCount == 1)
        var changed = keys
        changed[0].isDefaultRoute = true
        #expect(memo.value(for: changed, compute: InterfaceOrderPolicy.orderedNames) == ["eth0", "eth1"])
        #expect(memo.computeCount == 2)
    }

    @Test func derivationCountsAllRowsWhateverTheFilter() {
        let items = [("a", "run"), ("b", "fail"), ("c", "run"), ("d", "idle")]
        let result = ServiceListPolicy.derive(
            items, filter: .running, search: "",
            isRunning: { $0.1 == "run" }, isFailed: { $0.1 == "fail" }, matches: { $0.0 == $1 })
        #expect(result.rows.map(\.0) == ["a", "c"])
        #expect((result.total, result.running, result.failed) == (4, 2, 1))
        let searched = ServiceListPolicy.derive(
            items, filter: .all, search: "d",
            isRunning: { $0.1 == "run" }, isFailed: { $0.1 == "fail" }, matches: { $0.0 == $1 })
        #expect(searched.rows.map(\.0) == ["d"])
        #expect(searched.running == 2)
    }

    /// Someone who looks up a stopped service under the Running filter must find it.
    @Test func searchFindsItemsOutsideTheFilter() {
        let items = [("web", "run"), ("database", "idle"), ("mail", "fail")]
        for filter in [ServiceListFilter.running, .failed, .all] {
            let result = ServiceListPolicy.derive(
                items, filter: filter, search: "database",
                isRunning: { $0.1 == "run" }, isFailed: { $0.1 == "fail" }, matches: { $0.0 == $1 })
            #expect(result.rows.map(\.0) == ["database"])
        }
    }
}
