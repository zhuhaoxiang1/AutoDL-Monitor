import Foundation

extension MonitorTests {
    /// A Pro rule armed to create a fresh Pro (no source instance) the first time the data center's Pro pool shows
    /// enough idle cards of the model. Every request is answered by `StubProtocol`.
    @MainActor
    static func proAutoCreateRegressions() async {
        // The console's Pro create body and its CUDA floor.
        check(AutoDLAPI.proMachineCUDA(imageCUDA: "12.8") == 128 && AutoDLAPI.proMachineCUDA(imageCUDA: "12.3") == 124
              && AutoDLAPI.proMachineCUDA(imageCUDA: "") == 120 && AutoDLAPI.proMachineCUDA(imageCUDA: "13.5") == 130,
              "The Pro CUDA floor is the smallest console choice not below the image's CUDA")
        let body = try? AutoDLAPI.proCreateBody(dataCenter: "westDC3", specID: 7, gpuCount: 2, imageUUID: "base-x",
                                                 imageIsBase: true, machineCUDA: 124, expandGB: 50)
        let info = body?["instance_info"] as? [String: Any]
        check(info?["data_center_list"] as? [String] == ["westDC3"] && info?["base_image_uuid"] as? String == "base-x"
              && info?["private_image_uuid"] as? String == "" && info?["expand_system_disk"] as? Int64 == 80 * 1_073_741_824
              && (info?["gpu_spec_info"] as? [String: Int])?["id"] == 7 && info?["machine_cuda_v"] as? Int == 124,
              "The Pro create body mirrors the console's create page")
        check((try? AutoDLAPI.proCreateBody(dataCenter: "neimengDC3", specID: 7, gpuCount: 1, imageUUID: "x",
                                            imageIsBase: true, machineCUDA: 120, expandGB: 0)) == nil,
              "A data center without Pro cannot be ordered in")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: config)
        for scenario in ["create", "short", "spec-gone", "ambiguous"] {
            StubProtocol.reset()
            var ordered = false
            StubProtocol.setHandler { path, _ in
                if path.hasSuffix("/machine_pro/gpu_type") { return proStock(idle: scenario == "short" ? 1 : 4) }
                if path.hasSuffix("/machine_pro/gpu_spec_config") { return proSpecsReply(id: scenario == "spec-gone" ? 9 : 7) }
                if path.hasSuffix("/order/instance/pro/create/payg") {
                    ordered = true
                    return scenario == "ambiguous" ? .fail(URLError(.timedOut)) : ok("pro-fresh")
                }
                if path.hasSuffix("/instance/pro") {
                    return ok(["list": ordered ? [proCloneRaw("pro-fresh", status: "running", diskGB: 80)] : []])
                }
                if path.hasSuffix("/instance") { return ok(["list": [[String: Any]]()]) }
                if path.hasSuffix("/wallet") { return ok(["assets": 100_000]) }
                return ok([:])
            }
            let suite = "hunao.tests.pro-create.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            let account = AutoDLAccount(id: "pro-create-account", name: "测试", token: "offline-pro-create", isSubAccount: false)
            let market = MarketStore(defaults: defaults, session: session)
            market.setRegionCatalog([CatalogRegion(sign: "west-B", name: "西北B区", dataCenter: "westDC3"),
                                     CatalogRegion(sign: "neimeng-a", name: "内蒙A区", dataCenter: "neimengDC3")])
            check(market.supportsPro(regionSign: "west-B") && !market.supportsPro(regionSign: "neimeng-a"),
                  "Only Pro data centers offer the Pro section")
            let monitor = AccountMonitor(account: account, app: nil, defaults: defaults, session: session, market: market)
            monitor.cloneConfirmationWindow = 0.08
            monitor.cloneConfirmationNanos = 10_000_000
            // No Pro instance at all: creating needs none.
            monitor.activate(instances: [], saved: false)
            market.setCreateHandler { rule, hits in monitor.autoCreate(rule: rule, hits: hits) }
            market.setCloneHandler { _, _ in false }
            market.addProRule(regionSign: "west-B", regionName: "西北B区", gpuName: proModel, minCards: 1)
            let ruleID = market.alertRules.first(where: \.pro)!.id
            let key = RegionAlertRule.createKeyPrefix + ruleID
            market.setProAutoCreate(id: ruleID, accountID: account.id, imageUUID: "base-pro", imageName: "PyTorch 2.8",
                                    imageIsBase: true, imageCUDA: "12.8", specID: 7, specName: "标准规格",
                                    expandGB: 50, cards: 2)
            let armedRule = market.alertRules.first { $0.id == ruleID }
            check(armedRule?.autoCreate == true && armedRule?.autoClone == false && armedRule?.minCards == 2
                  && armedRule?.proSpecID == 7, "A Pro rule arms a create with spec, image and cards")
            await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                     accountForSource: { _ in nil }, accountForID: { $0 == account.id ? account : nil })
            await waitUntil("Pro create settled") { !monitor.cloneInFlight }
            await settle()
            let posts = StubProtocol.count("/order/instance/pro/create/payg")
            let live = market.alertRules.first { $0.id == ruleID }
            switch scenario {
            case "create":
                check(posts == 1, "An armed Pro create orders once when the pool has enough cards")
                let order = StubProtocol.log.first { $0.path.hasSuffix("/order/instance/pro/create/payg") }?.body
                let sent = order?["instance_info"] as? [String: Any]
                check(sent?["req_gpu_amount"] as? Int == 2 && sent?["machine_cuda_v"] as? Int == 128
                      && sent?["base_image_uuid"] as? String == "base-pro"
                      && sent?["expand_system_disk"] as? Int64 == 80 * 1_073_741_824,
                      "The Pro create orders the armed cards, image, CUDA floor and system disk")
                check(StubProtocol.count("/order/instance/pro/clone/payg") == 0, "A Pro create needs no source")
                check(live?.autoCreate == false, "A fired Pro create is spent")
                check(monitor.pendingOrder(key: key) == nil, "A running GPU Pro with the asked system disk confirms the order")
                await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                         accountForSource: { _ in nil }, accountForID: { _ in account })
                await settle()
                check(StubProtocol.count("/order/instance/pro/create/payg") == 1, "A spent Pro create never orders twice")
            case "short":
                check(posts == 0 && live?.autoCreate == true, "Fewer idle Pro cards than asked do not order")
            case "spec-gone":
                check(posts == 0 && live?.autoCreate == false, "A spec no longer offered withdraws the Pro create")
            default:
                check(posts == 1 && monitor.pendingOrder(key: key) != nil, "An ambiguous Pro create stays guarded")
                market.setProAutoCreate(id: ruleID, accountID: account.id, imageUUID: "base-pro", imageName: "PyTorch 2.8",
                                        imageIsBase: true, imageCUDA: "12.8", specID: 7, specName: "标准规格",
                                        expandGB: 50, cards: 2)
                await market.watchRegion(account: account, regionSign: "west-B", chargeType: "payg",
                                         accountForSource: { _ in nil }, accountForID: { _ in account })
                await settle()
                check(StubProtocol.count("/order/instance/pro/create/payg") == 1, "Re-arming cannot bypass an unknown Pro create")
            }
            await waitUntil("Pro create final settle") { !monitor.cloneInFlight }
            monitor.stop(forgetSettings: false)
            defaults.removePersistentDomain(forName: suite)
        }
    }
}
