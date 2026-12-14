import Foundation

/// 容器实例Pro: listed from `/instance/pro`, stock read per data center from `/machine_pro/gpu_type`, powered through
/// `/instance/pro/power_on|off`. Every request is answered by `StubProtocol`; nothing reaches AutoDL.
extension MonitorTests {
    static let proModel = "NVIDIA RTX PRO 6000"

    static func proRaw(_ id: String, status: String = "shutdown", cards: Int = 1, dataCenter: String = "westDC3") -> [String: Any] {
        [
            "uuid": id, "name": "inst-\(id)", "status": status, "machine_id": "host-\(id)",
            "snapshot_gpu_alias_name": proModel, "req_gpu_amount": cards, "region_name": "西北B区",
            "charge_type": "payg", "additional_info": ["data_center": dataCenter]
        ]
    }

    static func proStock(idle: Int, model: String = proModel) -> StubProtocol.Reply {
        ok([
            ["gpu_type": model, "gpu_idle_num": idle, "gpu_total_number": 40,
             "user_define_name": model.replacingOccurrences(of: "NVIDIA ", with: "")],
            ["gpu_type": "RTX 4090", "gpu_idle_num": 9, "gpu_total_number": 90, "user_define_name": "RTX 4090"]
        ])
    }

    static var proDelays: [TimeInterval] { (0...5).map { AccountMonitor.proAutoRetryDelay(strikes: $0) } }

    @MainActor
    static func proRegressions() async {
        proParsing()
        await proAutoStart()
        await proListFailureKeepsTarget()
        await proNoCardStart()
        await proAutoStartBackoff()
        await proStaleStateAndConfirmation()
        await malformedProResponses()
    }

    static func proParsing() {
        let pro = AutoDLInstance.parsePro(proRaw("pro-p1", status: "shutdown_by_starting_error"))!
        check(pro.isPro && pro.dataCenter == "westDC3", "A Pro row is marked Pro and keeps its data center")
        check(pro.machineID == "westDC3", "A Pro instance is watched on its data center, not on the host it last ran on")
        check(pro.gpuName == proModel && pro.gpuCount == 1, "The Pro model comes from snapshot_gpu_alias_name")
        check(pro.state == .stopped, "A Pro instance shut down by a start error can be powered on again")
        check(pro.hostLabel == "数据中心 westDC3", "Pro instances are labelled by data center")
        let regular = AutoDLInstance.parse(raw("R"))!
        check(!regular.isPro && regular.machineID == "machine-R", "Regular instances stay bound to their host")
        let regularStartError = AutoDLInstance.parse(raw("R2", status: "shutdown_by_starting_error"))!
        check(regularStartError.state == .unknown, "Regular instances keep their old handling of start errors")
        var mixed = proRaw("pro-p2")
        mixed["gpu_type_name"] = "RTX PRO 6000 96G"
        mixed["usage_info"] = ["data_disk_total_size": 0, "data_disk_used_size": 0, "root_fs_total_size": 32_212_254_720]
        let mixedPro = AutoDLInstance.parsePro(mixed)!
        check(mixedPro.gpuName == proModel, "A Pro instance's model is its alias name, the one Pro stock lists")
        check(mixedPro.dataDiskTotal == nil && mixedPro.dataDiskFree == nil, "Pro shows no data disk instead of 0 B")
        check(MonitorTests.proDelays == [60, 120, 240, 480, 960, 960], "Pro auto-start waits double up to 16 minutes")
        check(AutoDLAPI.normalizedGPUName("NVIDIA  RTX PRO 6000") == AutoDLAPI.normalizedGPUName("rtx pro 6000"),
              "The NVIDIA prefix, case and spacing do not split a model")
    }

    // 1. A Pro target is listed next to regular instances and auto-started from data-center stock.
    @MainActor
    static func proAutoStart() async {
        StubProtocol.reset()
        let regular = [raw("A")]
        var pro = [proRaw("pro-1", cards: 2)]
        var idle = 1
        StubProtocol.setHandler { path, _ in
            switch true {
            case path.hasSuffix("/instance/pro/power_on"): return ok([:])
            case path.hasSuffix("/instance/pro"): return ok(["list": pro])
            case path.hasSuffix("/machine_pro/gpu_type"): return proStock(idle: idle)
            case path.hasSuffix("/instance"): return ok(["list": regular])
            case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
            case path.hasSuffix("/user/machine/list"): return machines([("machine-A", 0)])
            default: return ok([:])
            }
        }
        let (monitor, _, cleanup) = makeMonitor(selected: "pro-1", autoStart: true)
        defer { cleanup() }
        monitor.activate(
            instances: regular.compactMap(AutoDLInstance.parse) + pro.compactMap(AutoDLInstance.parsePro),
            saved: false
        )
        await waitUntil("Pro stock read") { monitor.stock?.instanceID == "pro-1" }
        check(monitor.instances.map(\.id) == ["A", "pro-1"], "Pro instances are listed after the regular ones")
        check(monitor.lostTarget == nil && monitor.selectedInstance?.id == "pro-1", "A Pro instance can be the target")
        check(monitor.stock?.idleGPUs == 1 && monitor.stock?.isAvailable == false, "One idle card does not satisfy a 2-card Pro instance")
        check(StubProtocol.count("/user/machine/list") == 0, "A Pro target never queries the host-bound stock")
        let stockBody = StubProtocol.log.last { $0.path.hasSuffix("/machine_pro/gpu_type") }?.body
        check(stockBody?["data_center_list"] as? [String] == ["westDC3"], "Stock is read for the instance's data center")
        check(StubProtocol.count("/power_on") == 0, "No power-on without enough cards")

        idle = 2
        monitor.refreshNow()
        await waitUntil("Pro auto power-on") { StubProtocol.count("/instance/pro/power_on") == 1 }
        let request = StubProtocol.log.last { $0.path.hasSuffix("/instance/pro/power_on") }
        check(request?.body["instance_uuid"] as? String == "pro-1", "The Pro target itself is powered on")
        check(request?.body["payload"] as? String == "", "A Pro GPU boot sends the console's empty payload")
        check(StubProtocol.count("/instance/power_on") == 0, "The regular power-on route is never used for Pro")
        await waitUntil("lock released") { !monitor.isBusy("pro-1") }
        check(!monitor.activity.contains { $0.title == "自动开机成功" }, "A submitted Pro boot waits for a running observation")
        pro = [proRaw("pro-1", status: "running", cards: 2)]
        monitor.refreshNow()
        await waitUntil("Pro GPU running confirmed") { monitor.activity.contains { $0.title == "自动开机成功" } }
        monitor.refreshNow()
        await settle()
        check(monitor.activity.filter { $0.title == "自动开机成功" }.count == 1, "Confirmed GPU running is announced exactly once")
    }

    // 2. A failing Pro list keeps the Pro target instead of reporting it vanished.
    @MainActor
    static func proListFailureKeepsTarget() async {
        StubProtocol.reset()
        let regular = [raw("A")]
        var proReply: StubProtocol.Reply = ok(["list": [proRaw("pro-1")]])
        StubProtocol.setHandler { path, _ in
            switch true {
            case path.hasSuffix("/instance/pro"): return proReply
            case path.hasSuffix("/machine_pro/gpu_type"): return proStock(idle: 0)
            case path.hasSuffix("/instance"): return ok(["list": regular])
            case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
            default: return ok([:])
            }
        }
        let (monitor, _, cleanup) = makeMonitor(selected: "pro-1", autoStart: true)
        defer { cleanup() }
        monitor.activate(
            instances: regular.compactMap(AutoDLInstance.parse) + [proRaw("pro-1")].compactMap(AutoDLInstance.parsePro),
            saved: false
        )
        await waitUntil("first Pro stock") { monitor.stock?.instanceID == "pro-1" }

        proReply = .fail(URLError(.timedOut))
        let before = StubProtocol.count("/instance/pro")
        monitor.refreshNow()
        await waitUntil("Pro list retried") { StubProtocol.count("/instance/pro") > before }
        await settle()
        check(monitor.lostTarget == nil, "A failed Pro list does not make the Pro target vanish")
        check(monitor.selectedInstance?.id == "pro-1", "The Pro target stays selected")
        check(monitor.instances.contains { $0.id == "pro-1" }, "The last known Pro instances are kept")
        check(monitor.activity.contains { $0.title == "容器实例Pro 同步失败" }, "The failure is reported")

        proReply = ok(["unexpected": true])
        monitor.refreshNow()
        await settle()
        check(monitor.selectedInstance?.id == "pro-1" && monitor.lostTarget == nil, "Malformed Pro responses preserve the target")

        // A successful empty Pro list is a real release.
        proReply = ok(["list": [[String: Any]]()])
        monitor.refreshNow()
        await waitUntil("released Pro target flagged") { monitor.lostTarget?.id == "pro-1" }
        check(StubProtocol.count("/power_on") == 0, "Nothing was powered on along the way")
    }

    // 3. A no-card start of a Pro instance goes through the Pro route with `non_gpu`.
    @MainActor
    static func proNoCardStart() async {
        StubProtocol.reset()
        let pro = [proRaw("pro-2")]
        StubProtocol.setHandler { path, _ in
            switch true {
            case path.hasSuffix("/instance/pro/power_on"): return ok([:])
            case path.hasSuffix("/instance/pro"): return ok(["list": pro])
            case path.hasSuffix("/machine_pro/gpu_type"): return proStock(idle: 0, model: "H800")
            case path.hasSuffix("/instance"): return ok(["list": [[String: Any]]()])
            case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
            default: return ok([:])
            }
        }
        let (monitor, _, cleanup) = makeMonitor(selected: "pro-2")
        defer { cleanup() }
        monitor.activate(instances: pro.compactMap(AutoDLInstance.parsePro), saved: false)
        await waitUntil("Pro stock read") { monitor.stock?.instanceID == "pro-2" }
        check(monitor.stock?.machineFound == false, "A data center without the model reports no matching cards")
        check(monitor.availabilityHeadline == "数据中心暂无该型号空卡", "The headline speaks of the data center")
        monitor.powerOn(instance: monitor.instances[0], noCard: true)
        await waitUntil("Pro no-card start sent") { StubProtocol.count("/instance/pro/power_on") == 1 }
        let request = StubProtocol.log.last { $0.path.hasSuffix("/instance/pro/power_on") }
        check(request?.body["payload"] as? String == "non_gpu", "A Pro no-card boot sends non_gpu")
        await waitUntil("lock released") { !monitor.isBusy("pro-2") }
    }

    // 4. A Pro auto-start that falls back to off waits longer before the next try; running clears that.
    @MainActor
    static func proAutoStartBackoff() async {
        StubProtocol.reset()
        var status = "shutdown"
        StubProtocol.setHandler { path, _ in
            switch true {
            case path.hasSuffix("/instance/pro/power_on"): return ok([:])
            case path.hasSuffix("/instance/pro"): return ok(["list": [proRaw("pro-3", status: status, cards: 2)]])
            case path.hasSuffix("/machine_pro/gpu_type"): return proStock(idle: 4)
            case path.hasSuffix("/instance"): return ok(["list": [[String: Any]]()])
            case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
            default: return ok([:])
            }
        }
        let (monitor, _, cleanup) = makeMonitor(selected: "pro-3", autoStart: true)
        defer { cleanup() }
        monitor.activate(instances: [proRaw("pro-3", cards: 2)].compactMap(AutoDLInstance.parsePro), saved: false)
        await waitUntil("first Pro auto-start") { StubProtocol.count("/instance/pro/power_on") == 1 }
        await waitUntil("lock released") { !monitor.isBusy("pro-3") }
        check(monitor.activity.contains { $0.title == "自动开机请求已提交" }, "Accepted requests are reported as submitted")
        check(!monitor.activity.contains { $0.title == "自动开机成功" }, "Acceptance alone never announces successful GPU allocation")

        // The list has not caught up yet: a plain shutdown is not a miss.
        monitor.refreshNow()
        await settle()
        check(monitor.proAutoStrikes["pro-3"] == nil, "A list that still says shutdown is not counted as a failed start")

        status = "starting"
        monitor.refreshNow()
        await waitUntil("starting seen") { monitor.instances.first?.rawStatus == "starting" }
        status = "shutdown_by_starting_error"
        monitor.refreshNow()
        await waitUntil("miss recorded") { monitor.proAutoStrikes["pro-3"] == 1 }
        check(monitor.instances.first?.state == .stopped, "A Pro start error can be powered on again")
        check(monitor.activity.contains { $0.title == "Pro 实例未能开机" }, "The miss is reported with the next wait")
        monitor.refreshNow()
        await settle()
        check(StubProtocol.count("/instance/pro/power_on") == 1, "No new automatic try inside the doubled wait")

        status = "running"
        monitor.refreshNow()
        await waitUntil("running clears misses") { monitor.proAutoStrikes["pro-3"] == nil }
    }

    @MainActor
    static func proStaleStateAndConfirmation() async {
        StubProtocol.reset()
        var idle = 0
        var status = "shutdown"
        var failing = false
        StubProtocol.setHandler { path, _ in
            switch true {
            case path.hasSuffix("/instance/pro/power_on"): return ok([:])
            case path.hasSuffix("/instance/pro"): return failing ? .fail(URLError(.timedOut)) : ok(["list": [proRaw("pro-confirm", status: status)]])
            case path.hasSuffix("/machine_pro/gpu_type"): return proStock(idle: idle)
            case path.hasSuffix("/instance"): return ok(["list": [[String: Any]]()])
            case path.hasSuffix("/wallet"): return ok(["assets": 100_000])
            default: return ok([:])
            }
        }
        let (monitor, _, cleanup) = makeMonitor(selected: "pro-confirm", autoStart: true)
        defer { cleanup() }
        monitor.activate(instances: [proRaw("pro-confirm")].compactMap(AutoDLInstance.parsePro), saved: false)
        await waitUntil("initial empty Pro stock") { monitor.stock != nil }
        failing = true
        idle = 4
        monitor.refreshNow()
        await waitUntil("Pro list marked stale") { monitor.proListFailing }
        await settle()
        check(StubProtocol.count("/instance/pro/power_on") == 0, "Fresh stock cannot authorize a boot using stale Pro state")
        failing = false
        monitor.refreshNow()
        await waitUntil("recovered Pro submits boot") { StubProtocol.count("/instance/pro/power_on") == 1 }
        await waitUntil("confirmation lock released") { !monitor.isBusy("pro-confirm") }
        monitor.proAutoConfirmationWindow = 0
        monitor.refreshNow()
        await waitUntil("plain shutdown confirmation timeout") { monitor.proAutoStrikes["pro-confirm"] == 1 }
        check(StubProtocol.count("/instance/pro/power_on") == 1, "A confirmation timeout enters backoff without resubmitting")
        status = "running"
        monitor.refreshNow()
        await waitUntil("manual running clears timeout strikes") { monitor.proAutoStrikes["pro-confirm"] == nil }
    }

    static func malformedProResponses() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        let api = AutoDLAPI(token: "offline-pro-test", session: URLSession(configuration: config))
        for data in [NSNull(), ["unexpected": true], "bad", ["list": [["name": "missing-id"]]]] as [Any] {
            StubProtocol.setHandler { _, _ in ok(data) }
            do {
                _ = try await api.fetchProInstances()
                check(false, "Malformed Pro responses must throw")
            } catch {
                check(true, "Malformed Pro responses throw instead of reporting release")
            }
        }
        StubProtocol.setHandler { _, _ in ok(["list": [[String: Any]]()]) }
        do {
            let empty = try await api.fetchProInstances()
            check(empty.isEmpty, "A valid empty Pro list remains a genuine release")
        } catch { check(false, "Valid empty Pro lists must parse") }
    }
}
