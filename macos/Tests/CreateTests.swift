import Foundation

extension MonitorTests {
    /// An account with no instance in the rule's region, armed to create one from a private image.
    @MainActor
    final class CreateFixture {
        let defaults: UserDefaults
        let suite = "hunao.tests.create.\(UUID().uuidString)"
        let session: URLSession
        let market: MarketStore
        let monitor: AccountMonitor
        let ruleID = "region-a|RTX 4090"
        var key: String { RegionAlertRule.createKeyPrefix + ruleID }

        init(cards: Int = 2, expandGB: Int = 0, arm: Bool = true, accountID: String = "create-account") {
            defaults = UserDefaults(suiteName: suite)!
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubProtocol.self]
            session = URLSession(configuration: config)
            market = MarketStore(defaults: defaults, session: session)
            let account = AutoDLAccount(id: accountID, name: "测试", token: "offline-create-credential", isSubAccount: false)
            monitor = AccountMonitor(account: account, app: nil, defaults: defaults, session: session, market: market)
            monitor.cloneConfirmationWindow = 0.08
            monitor.cloneConfirmationNanos = 10_000_000
            market.addRule(regionSign: "region-a", regionName: "测试区", gpuName: "RTX 4090", minCards: cards)
            market.setCreateHandler { [weak monitor] rule, hits in monitor?.autoCreate(rule: rule, hits: hits) ?? false }
            if arm { self.arm(expandGB: expandGB) }
            monitor.activate(instances: [], saved: false)
        }

        func arm(expandGB: Int = 0, accountID: String = "create-account", base: Bool = false, cuda: String = "") {
            market.setAutoCreate(
                id: ruleID, enabled: true, accountID: accountID,
                imageUUID: base ? "base-image-offline" : "image-offline", imageName: "my-train",
                imageIsBase: base, imageCUDA: cuda, expandGB: expandGB
            )
        }

        var rule: RegionAlertRule { market.alertRules.first { $0.id == ruleID }! }

        func scan(
            _ entries: [(id: String, idle: Int, price: Double)] = [("new-machine", 2, 1)],
            cap: Int64 = 500 * 1_073_741_824, cuda: [String: Double] = [:]
        ) {
            market.ingest(regionSign: "region-a", machines: entries.map {
                MarketMachine(id: $0.id, alias: $0.id, gpuName: "RTX 4090", regionName: "测试区", regionSign: "region-a",
                              gpuNumber: 8, gpuIdle: $0.idle, hourlyPrice: $0.price, maxDataDiskExpand: cap,
                              highestCUDA: cuda[$0.id])
            })
        }

        func close() {
            monitor.stop(forgetSettings: false)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    static func createReply(path: String, list: [[String: Any]] = []) -> StubProtocol.Reply {
        switch true {
        case path.hasSuffix("/instance"): return ok(["list": list])
        case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
        default: return ok([:])
        }
    }

    @MainActor
    static func createRegressions() async {
        // The cheapest machine with enough cards on one host is ordered once, with the console's create body.
        StubProtocol.reset()
        var ordered = false
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/order/instance/create/payg") { ordered = true; return ok("created-instance") }
            return createReply(path: path, list: ordered ? [cloneRaw("created-instance", status: "running", mode: "gpu", expansionGB: 0)] : [])
        }
        let f = CreateFixture()
        f.scan([("too-few", 1, 0.5), ("pricey", 4, 3), ("cheap", 2, 2)])
        await waitUntil("create settled") { !f.monitor.cloneInFlight }
        check(StubProtocol.count("/order/instance/create/payg") == 1, "One create order for a matching scan")
        check(StubProtocol.count("/order/instance/clone/payg") == 0 && StubProtocol.count("/instance/snapshot") == 0, "Create needs no source instance")
        let body = StubProtocol.log.first { $0.path.hasSuffix("/order/instance/create/payg") }!.body
        let info = body["instance_info"] as? [String: Any] ?? [:]
        let price = body["price_info"] as? [String: Any] ?? [:]
        check(info["machine_id"] as? String == "cheap" && price["machine_id"] as? String == "cheap", "The cheapest machine with ≥2 idle cards is chosen")
        check(info["req_gpu_amount"] as? Int == 2 && price["num"] as? Int == 2, "The rule's card count is ordered")
        check(info["private_image_uuid"] as? String == "image-offline" && info["base_image_uuid"] as? String == "", "The chosen private image is used")
        check(info["charge_type"] as? String == "payg" && price["charge_type"] as? String == "payg", "Create is pay-as-you-go")
        check(info["expand_data_disk"] as? Int == 0 && price["expand_data_disk"] as? Int == 0, "No data disk expansion by default")
        check(!f.rule.autoCreate, "The one-shot opt-in is spent by the order")
        check(f.monitor.pendingCloneOrders.isEmpty, "A GPU-mode instance with the asked disk confirms the order")
        f.scan([("cheap-2", 2, 1)])
        await settle()
        check(StubProtocol.count("/order/instance/create/payg") == 1, "A spent opt-in never orders a second instance")
        f.close()

        // An ambiguous response keeps a durable guard that relaunch, re-arming and re-adding the account respect.
        for response in [StubProtocol.Reply.fail(URLError(.timedOut)), .respond(500, [:]), ok([:])] {
            StubProtocol.reset()
            StubProtocol.setHandler { path, _ in
                if path.hasSuffix("/order/instance/create/payg") { return response }
                return createReply(path: path)
            }
            let f = CreateFixture()
            f.scan()
            await waitUntil("ambiguous create settled") { !f.monitor.cloneInFlight }
            check(StubProtocol.count("/order/instance/create/payg") == 1, "Exactly one paid POST on an ambiguous create")
            check(f.monitor.pendingCloneOrders[f.key]?.isCreate == true, "An ambiguous create remains protected")
            f.arm(); f.scan([("another", 2, 1)])
            await settle()
            check(StubProtocol.count("/order/instance/create/payg") == 1, "Re-arming cannot bypass an unknown create")
            let reopened = AccountMonitor(account: f.monitor.account, app: nil, defaults: f.defaults, session: f.session, market: f.market)
            check(reopened.pendingCloneOrders[f.key] != nil, "The create guard survives relaunch")
            reopened.stop(forgetSettings: false)
            let readded = AccountMonitor(
                account: AutoDLAccount(id: "re-added", name: "重新添加", token: "offline-re-added", isSubAccount: false),
                app: nil, defaults: f.defaults, session: f.session, market: f.market
            )
            check(readded.pendingOrder(key: f.key) != nil, "A changed local account ID cannot bypass the per-rule create guard")
            readded.stop(forgetSettings: false)
            let order = f.monitor.pendingCloneOrders[f.key]!
            f.monitor.acknowledgeCloneOrder(sourceID: f.key, orderID: "outdated")
            check(f.monitor.pendingCloneOrders[f.key] != nil, "An obsolete review cannot clear a newer create order")
            f.monitor.acknowledgeCloneOrder(sourceID: f.key, orderID: order.id)
            check(f.monitor.pendingOrder(key: f.key) == nil && !f.rule.autoCreate && f.rule.createAccountID == nil,
                  "Review releases the guard and withdraws the opt-in")
            f.close()
        }

        // Insufficient stock is retried on another machine within the three-order budget; nothing else re-arms.
        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/order/instance/create/payg") {
                return .respond(200, ["code": "MachineGpuNumUpdateFailed", "msg": "该主机空闲GPU数量不足，请更换主机。"])
            }
            return createReply(path: path)
        }
        let rejected = CreateFixture()
        for attempt in 1...3 {
            rejected.scan([("machine-\(attempt)", 2, 1)])
            await waitUntil("rejected create settled") { !rejected.monitor.cloneInFlight }
            check(StubProtocol.count("/order/instance/create/payg") == attempt, "Exactly \(attempt) create attempts")
            check(rejected.monitor.pendingCloneOrders.isEmpty, "An explicit rejection leaves no unknown create")
        }
        rejected.scan([("fourth", 2, 1)])
        await settle()
        check(StubProtocol.count("/order/instance/create/payg") == 3 && !rejected.rule.autoCreate, "No fourth create")
        rejected.close()

        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/order/instance/create/payg") { return .respond(200, ["code": "TORecharge", "msg": "余额不足"]) }
            return createReply(path: path)
        }
        let broke = CreateFixture()
        broke.scan()
        await waitUntil("permanent create rejection settled") { !broke.monitor.cloneInFlight }
        check(!broke.rule.autoCreate && broke.monitor.pendingCloneOrders.isEmpty, "A permanent rejection never re-arms the create")
        broke.close()

        // A machine that cannot add the asked data disk is skipped without spending the opt-in.
        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/order/instance/create/payg") { return .fail(URLError(.timedOut)) }
            return createReply(path: path)
        }
        let disk = CreateFixture(expandGB: 100)
        disk.scan([("small", 2, 1)], cap: 50 * 1_073_741_824)
        check(!disk.monitor.cloneInFlight && disk.rule.autoCreate, "Too little disk headroom keeps the rule armed")
        disk.scan([("large", 2, 1)])
        await waitUntil("disk create settled") { !disk.monitor.cloneInFlight }
        let diskBody = StubProtocol.log.first { $0.path.hasSuffix("/order/instance/create/payg") }?.body["instance_info"] as? [String: Any]
        check(diskBody?["machine_id"] as? String == "large", "The machine with enough disk headroom is ordered")
        check((diskBody?["expand_data_disk"] as? NSNumber)?.int64Value == 100 * 1_073_741_824, "The asked expansion is sent in bytes")
        disk.close()

        // Only the chosen account orders; arming one mode clears the other; removing the account withdraws it.
        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in createReply(path: path) }
        let other = CreateFixture(arm: false)
        other.arm(accountID: "somebody-else")
        other.scan()
        check(!other.monitor.cloneInFlight && StubProtocol.count("/order/instance/create/payg") == 0, "Another account's rule is not ordered here")
        other.market.setAutoClone(id: other.ruleID, enabled: true, sourceID: "A")
        check(other.rule.autoClone && !other.rule.autoCreate && other.rule.createAccountID == nil, "Arming a clone clears the create")
        other.arm()
        check(other.rule.autoCreate && !other.rule.autoClone && other.rule.cloneSourceID == nil, "Arming a create clears the clone")
        let persisted = MarketStore(defaults: other.defaults, session: other.session)
        check(persisted.alertRules.first?.createImageUUID == "image-offline" && persisted.alertRules.first?.autoCreate == true,
              "The create settings survive relaunch")
        other.monitor.stop(forgetSettings: true)
        check(!other.rule.autoCreate && other.rule.createAccountID == nil, "Removing the account withdraws its create rules")
        other.close()

        // A base image goes in base_image_uuid; machines whose driver is below the image's CUDA are skipped.
        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/order/instance/create/payg") { return .fail(URLError(.timedOut)) }
            return createReply(path: path)
        }
        let cuda = CreateFixture(arm: false)
        cuda.arm(base: true, cuda: "12.8")
        cuda.scan([("old-driver", 2, 1)], cuda: ["old-driver": 12.4])
        check(!cuda.monitor.cloneInFlight && cuda.rule.autoCreate, "A driver below the image CUDA keeps the rule armed")
        check(cuda.monitor.activity.first?.detail.contains("CUDA 12.8") == true, "The skip says the driver is too old")
        cuda.scan([("old-driver", 2, 1), ("new-driver", 2, 3), ("unreported", 2, 5)], cuda: ["old-driver": 12.4, "new-driver": 13.0])
        await waitUntil("base create settled") { !cuda.monitor.cloneInFlight }
        let baseInfo = StubProtocol.log.first { $0.path.hasSuffix("/order/instance/create/payg") }?.body["instance_info"] as? [String: Any]
        check(baseInfo?["machine_id"] as? String == "new-driver", "The cheapest machine whose driver runs the image is chosen")
        check(baseInfo?["base_image_uuid"] as? String == "base-image-offline" && baseInfo?["private_image_uuid"] as? String == "",
              "A base image is sent as base_image_uuid")
        cuda.close()

        // The console's base-image tree, as /image/all returns it, flattens to PyTorch NVIDIA x86 leaves.
        let tree: [[String: Any]] = [
            ["label": "PyTorch", "label_name": "PyTorch", "children": [
                ["label": "2.8.0", "label_name": "2.8.0", "children": [
                    ["label": "3.12(ubuntu22.04)", "label_name": "3.12(ubuntu22.04)", "children": [
                        ["label": "12.8", "label_name": ["chip_corp": "nvidia", "cpu_arch": "x86", "is_desktop": false, "uuid": "base-a", "v": "12.8"]],
                        ["label": "12.8", "label_name": ["chip_corp": "huawei", "cpu_arch": "arm", "is_desktop": false, "uuid": "base-npu", "v": "12.8"]]
                    ]]
                ]],
                ["label": "1.11.0", "label_name": "1.11.0", "children": [
                    ["label": "3.8(ubuntu20.04)", "label_name": "3.8(ubuntu20.04)", "children": [
                        ["label": "11.3", "label_name": ["chip_corp": "nvidia", "cpu_arch": "x86", "is_desktop": true, "uuid": "base-b", "v": "11.3"]]
                    ]]
                ]]
            ]],
            ["label": "TensorFlow", "label_name": "TensorFlow", "children": [
                ["label": "2.9.0", "label_name": "2.9.0", "children": [
                    ["label": "3.8(ubuntu20.04)", "label_name": "3.8(ubuntu20.04)", "children": [
                        ["label": "11.2", "label_name": ["chip_corp": "nvidia", "cpu_arch": "x86", "uuid": "base-tf", "v": "11.2"]]
                    ]]
                ]]
            ]]
        ]
        let parsed = AutoDLAPI.BaseImage.parseTree(tree, framework: "PyTorch")
        check(parsed.map(\.id) == ["base-a", "base-b"], "Only PyTorch NVIDIA x86 leaves are offered")
        check(parsed[0].python == "3.12" && parsed[0].ubuntu == "22.04" && parsed[0].cuda == "12.8" && parsed[0].frameworkVersion == "2.8.0",
              "Python, Ubuntu and CUDA are read from the tree")
        check(parsed[0].displayName == "PyTorch 2.8.0 · Python 3.12 · Ubuntu 22.04 · CUDA 12.8" && parsed[1].isDesktop, "The leaf is named like the console")
        let machine = MarketMachine(id: "m", alias: "m", gpuName: "A100", regionName: "r", regionSign: "r", gpuNumber: 8, gpuIdle: 2,
                                    hourlyPrice: 1, highestCUDA: 12.2)
        check(!AutoDLAPI.machineRuns(cuda: "12.8", machine: machine) && AutoDLAPI.machineRuns(cuda: "11.8", machine: machine)
              && AutoDLAPI.machineRuns(cuda: "", machine: machine), "The driver check matches the console's comparison")

        let legacy = Data(#"[{"regionSign":"region-a","regionName":"测试区","gpuName":"RTX 4090","minCards":1,"autoClone":false}]"#.utf8)
        let decoded = try? JSONDecoder().decode([RegionAlertRule].self, from: legacy)
        check(decoded?.first?.autoCreate == false && decoded?.first?.orderKey == nil, "Rules saved before auto-create still load")

        await createScanContext()
    }

    /// The background scan of a create rule queries with the ordering account and payg inventory.
    @MainActor
    static func createScanContext() async {
        StubProtocol.reset()
        StubProtocol.setHandler { path, _ in
            if path.hasSuffix("/machine/region/gpu_type") { return .hold("aggregate") }
            if path.hasSuffix("/user/machine/list") {
                return ok(["list": [["machine_id": "m", "gpu_name": "RTX 4090", "gpu_idle_num": 2, "region_sign": "region-a"]]])
            }
            return ok([:])
        }
        let suite = "hunao.tests.create-scan.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let market = MarketStore(defaults: defaults, session: URLSession(configuration: config))
        market.addRule(regionSign: "region-a", regionName: "测试区", gpuName: "RTX 4090")
        market.setAutoCreate(id: "region-a|RTX 4090", enabled: true, accountID: "A", imageUUID: "img", imageName: "img")
        let visible = AutoDLAccount(id: "B", name: "B", token: "offline-visible-B", isSubAccount: false)
        let owner = AutoDLAccount(id: "A", name: "A", token: "offline-create-A", isSubAccount: false)
        var calls = 0
        market.setCreateHandler { _, _ in calls += 1; return true }
        market.setCloneHandler { _, _ in preconditionFailure("A create rule must not reach the clone handler") }
        let scan = Task {
            await market.watchRegion(
                account: visible, regionSign: "region-a", chargeType: "monthly",
                accountForSource: { _ in nil }, accountForID: { $0 == "A" ? owner : nil }
            )
        }
        await waitUntil("create processed before aggregate count") { calls == 1 }
        let request = StubProtocol.log.first { $0.path.hasSuffix("/user/machine/list") }!
        check(request.authorization == owner.token, "Create scan uses the ordering account even when another is visible")
        check(request.body["charge_type"] as? String == "payg", "Create scan stays payg when the selected instance is monthly")
        StubProtocol.release("aggregate", with: ok([]))
        await scan.value
        check(!market.alertRules[0].autoCreate, "A started create spends the rule")
    }
}
