import Foundation

extension MonitorTests {
    static func proCloneRaw(_ id: String, status: String = "shutdown", diskGB: Int64 = 130) -> [String: Any] {
        var row = proRaw(id, status: status, cards: 2)
        row["start_mode"] = "gpu"
        row["expand_system_disk_size"] = diskGB * 1_073_741_824
        row["system_init_disk_size"] = 30 * 1_073_741_824
        row["root_fs_total_size"] = (diskGB - 2) * 1_073_741_824
        row["root_fs_used_size"] = 80 * 1_073_741_824
        row["image_info"] = ["image_type": "public", "image_name": "pytorch-pro-base"]
        row["additional_info"] = ["data_center": "westDC3", "machine_cuda_v": 128]
        row["cg_application_info"] = ["start_command": "sleep 1"]
        row["gpu_spec_config_id"] = 7
        return row
    }

    /// What the real `/instance/pro/snapshot` returns: config only, no uuid/status/card count/data center.
    static func proSnapshotOnly() -> [String: Any] {
        ["image": ["image_type": "public", "image_name": "pytorch-pro-base"], "snapshot_gpu_alias_name": proModel,
         "expand_system_disk_size": 130 * 1_073_741_824, "system_init_disk_size": 30 * 1_073_741_824,
         "machine_info_snapshot": ["data_center": "westDC3"], "cg_application_info": [String: Any]()]
    }

    static func proSpecsReply(id: Int = 7, memoryGB: Int64 = 20) -> StubProtocol.Reply {
        ok([["id": id, "gpu_spec_name": "标准规格", "cpu_num_from": 4, "cpu_num_to": 8,
             "memory_size_from": memoryGB * 1_073_741_824, "memory_size_to": 2 * memoryGB * 1_073_741_824,
             "gpu_spec_config_sku_info": [["type": "payg", "current_price": 3030]]]])
    }

    @MainActor
    static func proCloneRegressions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        for sub in [false, true] {
            StubProtocol.reset()
            StubProtocol.setHandler { path, body in
                if path.hasSuffix("/instance/pro/snapshot") { return ok(proSnapshotOnly()) }
                if path.hasSuffix("/instance/pro") { return ok(["list": [proCloneRaw("pro-other"), proCloneRaw("pro-source")]]) }
                if path.hasSuffix("/machine_pro/gpu_type") { return proStock(idle: 4) }
                if path.hasSuffix("/machine_pro/gpu_spec_config") { return proSpecsReply(id: body["gpu_name"] as? String == proModel ? 7 : 9) }
                if path.hasSuffix("/order/instance/pro/clone/payg") { return ok("pro-created") }
                return ok([:])
            }
            let api = AutoDLAPI(token: "offline-pro-clone", isSubAccount: sub, session: session)
            let source = try await api.fetchProCloneSource(instanceUUID: "pro-source")
            let models = try await api.fetchProGPUModels(dataCenter: source.instance.dataCenter)
            let targetGPU = models.last!.name
            let specs = try await api.fetchProGPUSpecs(gpuName: targetGPU)
            check(models.first?.name == proModel && models.first?.idle == 4, "Pro picker uses data-center stock")
            check(specs.first?.id == 9 && specs.first?.hourlyPrice == 3.03 && specs.first?.resources.isEmpty == false,
                  "Pro specs retain pricing and CPU/memory resources")
            let body = try AutoDLAPI.proCloneBody(source: source, specID: specs[0].id)
            let info = body["instance_info"] as! [String: Any]
            let price = body["price_info"] as! [String: Any]
            check(info["data_center_list"] as? [String] == ["westDC3"] && info["machine_id"] == nil,
                  "Pro clone schedules within a data center instead of choosing an ordinary host")
            check(info["expand_system_disk"] as? Int64 == 130 * 1_073_741_824,
                  "Allocated Pro disk capacity is preserved despite smaller filesystem accounting")
            check(info["copy_data_disk_after_clone"] as? Bool == false && info["expand_data_disk"] as? Int == 0,
                  "Pro clone does not request a nonexistent data disk")
            check(info["req_gpu_amount"] as? Int == 2 && price["num"] as? Int == 2,
                  "Pro clone preserves the source card count")
            check((info["gpu_spec_info"] as? [String: Int])?["id"] == 9 && info["machine_cuda_v"] as? Int == 128,
                  "Pro clone sends the chosen spec and source CUDA requirement")
            check(info["base_image_uuid"] as? String == "pytorch-pro-base"
                  && (info["cg_application_info"] as? [String: String])?["start_command"] == "sleep 1",
                  "Pro clone preserves base image and startup command")
            let uuid = try await api.cloneProInstance(source: source, specID: specs[0].id)
            check(targetGPU != source.instance.gpuName, "The Pro clone picker can target a different GPU model")
            check(uuid == "pro-created", "Pro clone UUID is parsed")
            let prefix = sub ? "/api/v1/sub_user" : "/api/v1"
            check(StubProtocol.log.contains { $0.path == prefix + "/order/instance/pro/clone/payg" },
                  "Pro paid clone uses the account's Pro route")
            check(StubProtocol.log.contains { $0.path == "/api/v1/machine_pro/gpu_spec_config" },
                  "Pro spec list uses the console's spec-list route outside the sub-user prefix")
            check(!StubProtocol.log.contains { $0.path.hasSuffix("/get/gpu_spec_config") },
                  "Pro spec list never calls the by-id lookup")
            check(StubProtocol.log.contains { $0.path == "/api/v1/machine_pro/gpu_type" }, "Pro stock remains outside the sub-user prefix")
        }

        let api = AutoDLAPI(token: "offline-pro-validation", session: session)
        for missing in ["req_gpu_amount", "system_init_disk_size", "expand_system_disk_size", "image_info"] {
            var bad = proCloneRaw("pro-source")
            bad.removeValue(forKey: missing)
            StubProtocol.setHandler { path, _ in path.hasSuffix("/instance/pro/snapshot") ? ok(proSnapshotOnly()) : ok(["list": [bad]]) }
            do {
                _ = try await api.fetchProCloneSource(instanceUUID: "pro-source")
                check(false, "An incomplete Pro snapshot cannot authorize a paid clone")
            } catch {
                check(true, "Missing Pro \(missing) fails closed")
            }
        }

        StubProtocol.setHandler { path, _ in
            path.hasSuffix("/instance/pro/snapshot") ? ok(proCloneRaw("pro-source")) : ok(["list": [proCloneRaw("pro-other")]])
        }
        do {
            _ = try await api.fetchProCloneSource(instanceUUID: "pro-source")
            check(false, "A Pro source missing from the list cannot authorize a paid clone")
        } catch {
            check(StubProtocol.count("/instance/pro/snapshot") == 0, "Pro clone source comes from the list row, not the snapshot")
        }

        for outcome in ["success", "unknown", "cancel", "changed", "running"] {
            StubProtocol.reset()
            var ordered = false
            var holdSnapshot = false
            StubProtocol.setHandler { path, body in
                if path.hasSuffix("/machine_pro/gpu_spec_config") { return proSpecsReply(id: body["gpu_name"] as? String == proModel ? 7 : 9) }
                if path.hasSuffix("/machine_pro/gpu_type") { return proStock(idle: 0) }
                if path.hasSuffix("/order/instance/pro/clone/payg") {
                    ordered = true
                    return outcome == "unknown" ? .fail(URLError(.timedOut)) : ok("pro-winner")
                }
                if path.hasSuffix("/instance/pro") {
                    if holdSnapshot { return .hold("pro-snapshot") }
                    let rows = ordered && outcome == "success"
                        ? [proCloneRaw("pro-source"), proCloneRaw("pro-winner", status: "running")]
                        : [proCloneRaw("pro-source")]
                    return ok(["list": rows])
                }
                if path.hasSuffix("/instance") { return ok(["list": [[String: Any]]()]) }
                if path.hasSuffix("/wallet") { return ok(["assets": 100_000]) }
                return ok([:])
            }
            let suite = "hunao.tests.pro-clone.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let account = AutoDLAccount(id: "pro-clone-account", name: "测试", token: "offline-pro-clone", isSubAccount: false)
            let market = MarketStore(defaults: defaults, session: session)
            market.setRegionCatalog([CatalogRegion(sign: "west-B", name: "西北B区", dataCenter: "westDC3")])
            let monitor = AccountMonitor(account: account, app: nil, defaults: defaults, session: session, market: market)
            monitor.cloneConfirmationWindow = 0.08
            monitor.cloneConfirmationNanos = 10_000_000
            monitor.activate(instances: [AutoDLInstance.parsePro(proCloneRaw("pro-source"))!], saved: false)
            await waitUntil("Pro clone initial stock") { monitor.stock != nil }
            let (source, models) = try await monitor.fetchProCloneOptions(sourceID: "pro-source")
            let targetGPU = models.last!.name
            let spec = try await monitor.fetchProCloneSpecs(gpuName: targetGPU)[0]
            monitor.setAutoStart(true)
            let held = ["cancel", "changed", "running"].contains(outcome)
            holdSnapshot = held
            check(monitor.startProClone(source: source, gpuName: targetGPU, spec: spec), "Pro clone starts from a stopped Pro")
            check(!monitor.startProClone(source: source, gpuName: targetGPU, spec: spec), "A second Pro clone cannot overlap the source lock")
            if held {
                await waitUntil("Pro pre-order snapshot held") { StubProtocol.heldCount("pro-snapshot") >= 1 }
                monitor.powerOn(instance: source.instance)
                await settle()
                check(StubProtocol.count("/instance/pro/power_on") == 0, "Source power-on cannot race Pro clone preparation")
                if outcome == "cancel" { monitor.cancelPreparingClone(sourceID: "pro-source") }
                let updated = proCloneRaw("pro-source", status: outcome == "running" ? "running" : "shutdown",
                                          diskGB: outcome == "changed" ? 140 : 130)
                holdSnapshot = false
                StubProtocol.release("pro-snapshot", with: ok(["list": [updated]]))
            }
            await waitUntil("Pro clone settled") { !monitor.cloneInFlight }
            let posts = StubProtocol.count("/order/instance/pro/clone/payg")
            check(posts == (held ? 0 : 1), "Pro \(outcome) sends only its authorized paid request")
            check(StubProtocol.count("/order/instance/clone/payg") == 0, "Pro never reaches the ordinary clone route")
            if outcome == "success" {
                check(!monitor.autoStartEnabled, "Pro clone submission disables automatic source boot")
                check(monitor.pendingCloneOrders.isEmpty, "Confirmed Pro GPU mode and allocated system disk clear the order guard")
                check(market.consumedCloneSources.contains("pro-source"), "Confirmed Pro clone still consumes the one-instance task")
            } else if outcome == "unknown" {
                check(monitor.pendingCloneOrders["pro-source"]?.proSystemDiskBytes == 130 * 1_073_741_824,
                      "Ambiguous Pro orders retain system-disk verification data")
                let reopened = AccountMonitor(account: account, app: nil, defaults: defaults, session: session, market: market)
                check(reopened.pendingOrder(key: "pro-source") != nil, "Pro order protection survives relaunch")
                reopened.stop(forgetSettings: false)
                market.beginCloneTask(sourceID: "pro-source")
                check(!monitor.startProClone(source: source, gpuName: proModel, spec: spec), "Resetting task flags cannot bypass an unresolved Pro order")
            }
            monitor.stop(forgetSettings: false)
            defaults.removePersistentDomain(forName: suite)
        }
    }

    /// A Pro rule watches the data center's Pro pool and, once armed, clones a stopped Pro the first time it fires.
    @MainActor
    static func proAutoCloneRegressions() async {
        let gib: Int64 = 1_073_741_824
        let small = AutoDLAPI.ProGPUSpec(id: 7, name: "a", hourlyPrice: 1, memoryFrom: 20 * gib, memoryTo: 40 * gib)
        let sameOther = AutoDLAPI.ProGPUSpec(id: 9, name: "b", hourlyPrice: 2, memoryFrom: 20 * gib, memoryTo: 40 * gib)
        let large = AutoDLAPI.ProGPUSpec(id: 8, name: "c", hourlyPrice: 3, memoryFrom: 60 * gib, memoryTo: 120 * gib)
        let unknown = AutoDLAPI.ProGPUSpec(id: 10, name: "d", hourlyPrice: 3)
        check(sameOther.sameMemory(as: small) && !large.sameMemory(as: small) && !unknown.sameMemory(as: unknown),
              "A clone spec matches the source only on a known, identical memory range")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        for scenario in ["notify", "clone", "running", "disk", "short", "memory"] {
            StubProtocol.reset()
            var ordered = false
            var sourceStatus = scenario == "running" ? "running" : "shutdown"
            var sourceSpecResized = false
            StubProtocol.setHandler { path, body in
                if path.hasSuffix("/machine_pro/gpu_type") { return proStock(idle: scenario == "short" ? 1 : 4) }
                if path.hasSuffix("/machine_pro/gpu_spec_config") {
                    // "memory": the source has since been moved to spec 8 (more memory), so the armed spec 7 no longer matches.
                    if scenario == "memory" && sourceSpecResized {
                        guard case .respond(_, let small) = proSpecsReply(id: 7), case .respond(_, let large) = proSpecsReply(id: 8, memoryGB: 60),
                              let a = (small["data"] as? [[String: Any]])?.first, let b = (large["data"] as? [[String: Any]])?.first
                        else { return ok([]) }
                        return ok([a, b])
                    }
                    return proSpecsReply(id: body["gpu_name"] as? String == proModel ? 7 : 9)
                }
                if path.hasSuffix("/order/instance/pro/clone/payg") { ordered = true; return ok("pro-winner") }
                if path.hasSuffix("/instance/pro") {
                    var source = proCloneRaw("pro-source", status: sourceStatus)
                    if sourceSpecResized { source["gpu_spec_config_id"] = 8 }
                    var rows = [source]
                    if ordered { rows.append(proCloneRaw("pro-winner", status: "running")) }
                    return ok(["list": rows])
                }
                if path.hasSuffix("/instance") { return ok(["list": [[String: Any]]()]) }
                if path.hasSuffix("/wallet") { return ok(["assets": 100_000]) }
                return ok([:])
            }
            let suite = "hunao.tests.pro-auto.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let account = AutoDLAccount(id: "pro-auto-account", name: "测试", token: "offline-pro-auto", isSubAccount: false)
            let market = MarketStore(defaults: defaults, session: session)
            market.setRegionCatalog([CatalogRegion(sign: "west-B", name: "西北B区", dataCenter: "westDC3")])
            let monitor = AccountMonitor(account: account, app: nil, defaults: defaults, session: session, market: market)
            monitor.cloneConfirmationWindow = 0.08
            monitor.cloneConfirmationNanos = 10_000_000
            monitor.activate(instances: [AutoDLInstance.parsePro(proCloneRaw("pro-source", status: sourceStatus))!], saved: false)
            var alerts: [String] = []
            market.setAlertHandler { title, _, _ in alerts.append(title) }
            market.setCloneHandler { rule, hits in monitor.autoClone(rule: rule, hits: hits) }
            market.addProRule(regionSign: "west-B", regionName: "西北B区", gpuName: proModel, minCards: 1)
            market.addProRule(regionSign: "west-B", regionName: "西北B区", gpuName: proModel, minCards: 1)
            check(market.alertRules.filter(\.pro).count == 1, "A Pro model is watched once per data center")
            let ruleID = market.alertRules.first(where: \.pro)!.id
            check(market.rule(regionSign: "west-B", gpuName: proModel) == nil, "A Pro rule is not an ordinary-pool rule")
            if scenario != "notify" {
                market.setProAutoClone(id: ruleID, sourceID: "pro-source", specID: 7, specName: "标准规格",
                                       systemDiskBytes: (scenario == "disk" ? 120 : 130) * 1_073_741_824, minCards: 2)
                check(market.alertRules.first { $0.id == ruleID }?.autoClone == true, "Pro auto-clone arms with a reviewed spec")
            }
            if scenario == "memory" { sourceSpecResized = true }
            await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                     accountForSource: { _ in account })
            await waitUntil("Pro auto settled") { !monitor.cloneInFlight }
            await settle()
            let posts = StubProtocol.count("/order/instance/pro/clone/payg")
            check(StubProtocol.count("/machine_pro/gpu_type") >= 1 && StubProtocol.count("/machine/region/gpu_type") == 0,
                  "A Pro-only region polls the Pro pool, not ordinary machines")
            switch scenario {
            case "notify":
                check(alerts.contains { $0.contains("Pro 有空闲 \(proModel)") } && posts == 0, "An unarmed Pro rule only notifies")
            case "clone":
                check(posts == 1, "An armed Pro rule clones once when its model shows up")
                let order = StubProtocol.log.first { $0.path.hasSuffix("/order/instance/pro/clone/payg") }?.body
                let info = order?["instance_info"] as? [String: Any]
                check((info?["gpu_spec_info"] as? [String: Int])?["id"] == 7 && info?["req_gpu_amount"] as? Int == 2,
                      "Pro auto-clone orders the armed spec with the source's cards")
                check(market.alertRules.first { $0.id == ruleID }?.autoClone == false
                      && market.consumedCloneSources.contains("pro-source"), "A fired Pro auto-clone is spent")
                await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                         accountForSource: { _ in account })
                await settle()
                check(StubProtocol.count("/order/instance/pro/clone/payg") == 1, "A spent Pro rule never orders twice")
            case "running":
                check(posts == 0 && market.alertRules.first { $0.id == ruleID }?.autoClone == true,
                      "A running Pro source keeps the clone armed until it is shut down")
                sourceStatus = "shutdown"
                monitor.activate(instances: [AutoDLInstance.parsePro(proCloneRaw("pro-source"))!], saved: false)
                await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                         accountForSource: { _ in account })
                await waitUntil("Pro auto after shutdown") { StubProtocol.count("/order/instance/pro/clone/payg") == 1 }
                check(StubProtocol.count("/order/instance/pro/clone/payg") == 1, "Shutting the source down lets the armed clone fire")
            case "memory":
                check(posts == 0 && market.alertRules.first { $0.id == ruleID }?.autoClone == false,
                      "A spec whose memory differs from the source's withdraws the Pro auto-clone instead of ordering")
            case "disk":
                check(posts == 0 && market.alertRules.first { $0.id == ruleID }?.autoClone == false,
                      "A system disk different from the reviewed one withdraws the Pro auto-clone")
            default:
                check(posts == 0 && market.alertRules.first { $0.id == ruleID }?.autoClone == true,
                      "Fewer idle Pro cards than the source needs do not order")
            }
            await waitUntil("Pro auto final settle") { !monitor.cloneInFlight }
            monitor.stop(forgetSettings: false)
            defaults.removePersistentDomain(forName: suite)
        }
    }
}
