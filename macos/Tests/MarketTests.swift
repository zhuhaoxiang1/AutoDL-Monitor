import Foundation

extension MonitorTests {
    @MainActor
    static func regionRefreshRegressions() async {
        StubProtocol.reset()
        let suite = "hunao.tests.market.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let store = MarketStore(defaults: defaults, session: URLSession(configuration: config))
        let first = AutoDLAccount(id: "market-a", name: "A", token: "offline-market-a", isSubAccount: false)
        let second = AutoDLAccount(id: "market-b", name: "B", token: "offline-market-b", isSubAccount: true)
        store.setRegionCatalog([
            CatalogRegion(sign: "west-B", name: "西北B区", dataCenter: "westDC3"),
            CatalogRegion(sign: "west-E", name: "西北B区", dataCenter: "westDC3"),
            CatalogRegion(sign: "bj-B1", name: "北京B区", dataCenter: "beijingDC2")
        ])
        check(store.regionSign(for: AutoDLInstance.parsePro(proRaw("pro-region"))!) == "west-B",
              "Pro without region_sign resolves its region through the data center")

        func reply(_ sign: String, idle: Int = 2) -> StubProtocol.Reply {
            ok(["list": [["machine_id": "host-\(sign)", "gpu_name": sign == "bj-B1" ? "A800" : "RTX 4090",
                           "region_sign": sign, "gpu_number": 8, "gpu_idle_num": idle, "on_line": 2]], "result_total": 1])
        }
        var fail = false
        var holdOld = false
        var holdTypes = false
        StubProtocol.setHandler { path, body in
            if path.hasSuffix("/machine/region/gpu_type") {
                if holdTypes { return .hold("types") }
                if fail { return .fail(URLError(.timedOut)) }
                let sign = (body["region_sign_list"] as? [String])?.first ?? ""
                return ok([[sign == "bj-B1" ? "A800" : "RTX 4090": ["idle_gpu_num": 2, "total_gpu_num": 80]]])
            }
            if path.hasSuffix("/user/machine/list") {
                if holdOld { return .hold("old-region") }
                if fail { return .fail(URLError(.timedOut)) }
                return reply((body["region_sign_list"] as? [String])?.first ?? "")
            }
            return ok([:])
        }
        store.prepareContext(account: first, chargeType: "payg")
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg")
        await store.refreshGPUTypes(account: first, regionSign: "west-B")
        await store.refreshRegion(account: first, regionSign: "bj-B1", chargeType: "payg")
        await store.refreshGPUTypes(account: first, regionSign: "bj-B1")
        check(store.regionSnapshots["west-B"]?.models.first?.gpuName == "RTX 4090", "West uses its own stock")
        check(store.regionSnapshots["bj-B1"]?.models.first?.gpuName == "A800", "Switching regions uses different stock")
        check(store.gpuTypesByRegion["west-B"]?.first?.name != store.gpuTypesByRegion["bj-B1"]?.first?.name,
              "The model picker follows the region")
        let westRequest = StubProtocol.log.first { ($0.body["region_sign_list"] as? [String])?.contains("west-E") == true }
        check(westRequest?.body["region_sign_list"] as? [String] == ["west-B", "west-E"], "All pools of the selected region are requested")

        let before = StubProtocol.count("/user/machine/list")
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg")
        check(StubProtocol.count("/user/machine/list") == before, "Ordinary refresh reuses fresh cache")
        fail = true
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true)
        await store.refreshGPUTypes(account: first, regionSign: "west-B", force: true)
        check(StubProtocol.count("/user/machine/list") == before + 1, "Manual refresh bypasses fresh cache")
        check(store.regionErrors["west-B"] != nil && store.regionSnapshots["west-B"] != nil, "Failure preserves stock with an explicit stale marker")
        check(store.gpuTypeErrors["west-B"] != nil && store.gpuTypesByRegion["west-B"] != nil, "Picker failure preserves explicitly stale model counts")
        fail = false
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true)
        check(store.regionErrors["west-B"] == nil, "Successful refresh clears stale stock errors")

        holdOld = true
        let superseded = Task { await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true) }
        await waitUntil("held previous manual scan") { StubProtocol.heldCount("old-region") == 1 }
        holdOld = false
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true)
        StubProtocol.release("old-region", with: reply("west-B", idle: 99))
        await superseded.value
        check(store.regionSnapshots["west-B"]?.idleGPUs == 2, "A new manual refresh wins over an older response in the same context")

        holdTypes = true
        let typesTask = Task { await store.refreshGPUTypes(account: first, regionSign: "west-B", force: true) }
        await waitUntil("held model counts") { StubProtocol.heldCount("types") == 1 }
        await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true)
        check(store.regionSnapshots["west-B"] != nil && store.loadingGPUTypes.contains("west-B"), "Slow model counts do not block machine stock")
        holdTypes = false
        StubProtocol.release("types", with: ok([["RTX 4090": ["idle_gpu_num": 2, "total_gpu_num": 80]]]))
        await typesTask.value

        holdOld = true
        let old = Task { await store.refreshRegion(account: first, regionSign: "west-B", chargeType: "payg", force: true) }
        await waitUntil("held old account scan") { StubProtocol.heldCount("old-region") == 1 }
        holdOld = false
        await store.refreshRegion(account: second, regionSign: "bj-B1", chargeType: "monthly")
        check(store.regionSnapshots["west-B"] == nil && store.gpuTypesByRegion.isEmpty, "Changing account and charge type invalidates old display caches")
        StubProtocol.release("old-region", with: reply("west-B", idle: 99))
        await old.value
        check(store.regionSnapshots["west-B"] == nil, "Late old-account stock cannot reappear")
        check(StubProtocol.log.last { $0.path.hasSuffix("/user/machine/list") }?.body["charge_type"] as? String == "monthly", "New context uses its own charge type")

        holdOld = true
        let canceled = Task { await store.refreshRegion(account: second, regionSign: "bj-B1", chargeType: "monthly", force: true) }
        await waitUntil("held canceled scan") { StubProtocol.heldCount("old-region") == 1 }
        canceled.cancel()
        await canceled.value
        check(store.regionErrors["bj-B1"] == nil, "Canceling navigation does not mark cached stock as failed")
        check(!store.loadingRegions.contains("bj-B1"), "Canceled scans release their loading state")
        holdOld = false
        await store.refreshRegion(account: second, regionSign: "bj-B1", chargeType: "payg")
        check(store.regionSnapshots["bj-B1"] != nil && StubProtocol.log.last?.body["charge_type"] as? String == "payg", "Changing only charge type fetches fresh stock")
    }
}
