import Foundation
import SwiftUI

/// One machine as returned by `/user/machine/list`, trimmed to what the market view needs.
///
/// `gpu_idle_num` alone is NOT what can be rented. Measured against AutoDL's own market counts (`gpu_type`) over
/// 35 models in three data centers, the cards that really can be rented are the idle cards of machines that are
/// `on_line == 2` and still have a free instance slot (`binding_instance_num < max_instance_num`). Counting every
/// idle card overstated availability by 10x or more (e.g. 210 "idle" RTX 4090 in a region where 0 were rentable).
struct MarketMachine: Identifiable, Equatable {
    let id: String
    let alias: String
    let gpuName: String
    let regionName: String
    let regionSign: String
    let gpuNumber: Int
    let gpuIdle: Int
    /// Hourly pay-as-you-go price in yuan. AutoDL reports it in thousandths of a yuan.
    let hourlyPrice: Double?
    /// AutoDL `on_line`: 2 is online and rentable; other values (3, 4, 5, 6) are not, whatever their idle count.
    var onLine: Int = 2
    var bindingInstances: Int = 0
    /// 0 means the limit is unknown, which counts as no limit.
    var maxInstances: Int = 0
    /// How much data disk (bytes) can be added on top of the base one; nil when the list did not say.
    var maxDataDiskExpand: Int64? = nil
    /// Highest CUDA the machine's driver runs (e.g. 12.8); nil when the list did not say.
    var highestCUDA: Double? = nil

    /// Whether a NEW instance can be created here now: online and an instance slot is free.
    var isRentable: Bool {
        onLine == 2 && (maxInstances == 0 || bindingInstances < maxInstances)
    }

    /// Whether an EXISTING instance of the user's on this machine can start: it already owns its slot, so a full
    /// slot count does not block it, but the machine must be online.
    var isOnline: Bool { onLine == 2 }

    var hasIdleGPU: Bool { isRentable && gpuIdle > 0 && !gpuName.uppercased().hasPrefix("CPU") }

    static func parse(_ raw: [String: Any]) -> MarketMachine? {
        guard let id = jsonString(raw["machine_id"]) else { return nil }
        let price = jsonDouble(raw["payg_price"]).map { $0 / 1000 }
        return MarketMachine(
            id: id,
            alias: jsonString(raw["machine_alias"]) ?? id,
            gpuName: jsonString(raw["gpu_name"]) ?? jsonString(raw["gpu_type_name"]) ?? "GPU",
            regionName: jsonString(raw["region_name"]) ?? "未知区域",
            regionSign: jsonString(raw["region_sign"]) ?? "",
            gpuNumber: jsonInt(raw["gpu_number"]) ?? jsonInt(raw["gpu_num"]) ?? 0,
            gpuIdle: max(0, jsonInt(raw["gpu_idle_num"]) ?? 0),
            hourlyPrice: price,
            onLine: jsonInt(raw["on_line"]) ?? 2,
            bindingInstances: jsonInt(raw["binding_instance_num"]) ?? 0,
            maxInstances: jsonInt(raw["max_instance_num"]) ?? 0,
            maxDataDiskExpand: jsonInt64(raw["max_data_disk_expand_size"]),
            highestCUDA: jsonDouble(raw["highest_cuda_version"])
        )
    }
}

/// Machines of one GPU model inside one region pool.
struct MarketCell: Equatable {
    let regionSign: String
    let machines: [MarketMachine]

    var idleGPUs: Int { machines.reduce(0) { $0 + $1.gpuIdle } }
    var machineCount: Int { machines.count }
    var cheapest: Double? { machines.compactMap(\.hourlyPrice).min() }
    /// Largest idle count on a single machine: a multi-card instance can only land on one machine.
    var bestSingleMachine: Int { machines.map(\.gpuIdle).max() ?? 0 }
}

struct MarketRow: Identifiable, Equatable {
    let gpuName: String
    let machines: [MarketMachine]
    let error: String?

    var id: String { gpuName }
    var idleGPUs: Int { machines.reduce(0) { $0 + $1.gpuIdle } }
    var cheapest: Double? { machines.compactMap(\.hourlyPrice).min() }

    func cell(in regionSign: String) -> MarketCell? {
        let list = machines.filter { $0.regionSign == regionSign }
        return list.isEmpty ? nil : MarketCell(regionSign: regionSign, machines: list)
    }
}

struct MarketRegion: Identifiable, Equatable {
    let sign: String
    let name: String
    var id: String { sign }
}

/// A region pool from AutoDL's public region list. Pools sharing a name (e.g. west-B..E) form one data center.
struct CatalogRegion: Identifiable, Equatable {
    let sign: String
    let name: String
    let dataCenter: String

    var id: String { sign }

    static func parse(_ raw: [String: Any]) -> CatalogRegion? {
        guard let sign = jsonString(raw["region_sign"]), !sign.isEmpty else { return nil }
        if let visible = raw["visible"] as? Bool, !visible { return nil }
        return CatalogRegion(
            sign: sign,
            name: jsonString(raw["region_name"]) ?? sign,
            dataCenter: jsonString(raw["data_center"]) ?? ""
        )
    }
}

/// One GPU model's card counts in a region (or across several), idle ones included or not.
struct GPUTypeStat: Identifiable, Equatable {
    let name: String
    let idle: Int
    let total: Int

    var id: String { name }
    /// AutoDL lists CPU-only machines next to the GPUs; they are not something to wait for a card on.
    var isCPUOnly: Bool { name.uppercased().hasPrefix("CPU") }

    /// `data` is a list of `{ "<model>": { "idle_gpu_num": n, "total_gpu_num": m } }`.
    static func parseList(_ data: Any?) -> [GPUTypeStat] {
        guard let list = data as? [[String: Any]] else { return [] }
        return list
            .flatMap { entry in
                entry.compactMap { name, value -> GPUTypeStat? in
                    guard let stats = value as? [String: Any] else { return nil }
                    return GPUTypeStat(
                        name: name,
                        idle: max(0, jsonInt(stats["idle_gpu_num"]) ?? 0),
                        total: max(0, jsonInt(stats["total_gpu_num"]) ?? 0)
                    )
                }
            }
            .sorted { ($0.idle, $0.total, $1.name) > ($1.idle, $1.total, $0.name) }
    }
}

/// "Tell me when this model has idle cards in this region."
/// `minCards` is per machine: a multi-card instance can only land on a single machine.
struct RegionAlertRule: Codable, Identifiable, Equatable {
    var regionSign: String
    var regionName: String
    let gpuName: String
    var minCards: Int
    /// When set, the first sighting of a matching machine clones `cloneSourceID` onto it (pay-as-you-go, system disk
    /// + data disk, sparse-file optimisation). One-shot: switched off again as soon as a clone is attempted.
    var autoClone = false
    var cloneSourceID: String?
    var cloneAuthorizationID = UUID().uuidString
    /// When set, the first sighting of a matching machine creates a fresh pay-as-you-go instance there with
    /// `minCards` cards, under account `createAccountID`, from the private image `createImageUUID`. No source
    /// instance is needed. One-shot like auto-clone; a rule arms either the clone or the create, never both.
    var autoCreate = false
    var createAccountID: String?
    var createImageUUID: String?
    var createImageName: String?
    /// A public base image (PyTorch / Python / CUDA) rather than one of the account's saved images.
    var createImageIsBase = false
    /// The image's CUDA version, so machines whose driver cannot run it are skipped. Empty when unknown.
    var createImageCUDA = ""
    /// Data disk (GB) added on top of the machine's base one.
    var createExpandGB = 0
    /// A 容器实例Pro rule: watches the data center's Pro pool (`/machine_pro/gpu_type`, idle cards summed over the
    /// data center) instead of ordinary machines. Its auto-clone copies a stopped Pro of the same data center
    /// onto `gpuName` with GPU spec `proSpecID`. Its auto-create orders a fresh Pro with spec `proSpecID`, the
    /// create image, `minCards` cards and a system disk of 30 GB + `createExpandGB` (Pro has no data disk).
    var pro = false
    var proSpecID: Int?
    var proSpecName: String?
    /// The source's system disk as reviewed when arming; a different size at order time withdraws the clone.
    var proSystemDiskBytes: Int64?

    var id: String { pro ? "pro|\(regionSign)|\(gpuName)" : "\(regionSign)|\(gpuName)" }

    static let createKeyPrefix = "create|"

    var autoOrder: Bool { autoClone || autoCreate }

    /// What the one-shot opt-in, the retry budget and the durable order guard are counted under: the clone
    /// source, or the rule itself for a fresh instance. Kept after the opt-in is spent, like `cloneSourceID`.
    var orderKey: String? {
        if let cloneSourceID { return cloneSourceID }
        return createAccountID == nil ? nil : Self.createKeyPrefix + id
    }
}

extension RegionAlertRule {
    /// Rules saved before auto-clone / auto-create existed have no such keys.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        regionSign = try c.decode(String.self, forKey: .regionSign)
        regionName = try c.decode(String.self, forKey: .regionName)
        gpuName = try c.decode(String.self, forKey: .gpuName)
        minCards = try c.decode(Int.self, forKey: .minCards)
        autoClone = try c.decodeIfPresent(Bool.self, forKey: .autoClone) ?? false
        cloneSourceID = try c.decodeIfPresent(String.self, forKey: .cloneSourceID)
        cloneAuthorizationID = try c.decodeIfPresent(String.self, forKey: .cloneAuthorizationID) ?? UUID().uuidString
        autoCreate = try c.decodeIfPresent(Bool.self, forKey: .autoCreate) ?? false
        createAccountID = try c.decodeIfPresent(String.self, forKey: .createAccountID)
        createImageUUID = try c.decodeIfPresent(String.self, forKey: .createImageUUID)
        createImageName = try c.decodeIfPresent(String.self, forKey: .createImageName)
        createImageIsBase = try c.decodeIfPresent(Bool.self, forKey: .createImageIsBase) ?? false
        createImageCUDA = try c.decodeIfPresent(String.self, forKey: .createImageCUDA) ?? ""
        createExpandGB = try c.decodeIfPresent(Int.self, forKey: .createExpandGB) ?? 0
        pro = try c.decodeIfPresent(Bool.self, forKey: .pro) ?? false
        proSpecID = try c.decodeIfPresent(Int.self, forKey: .proSpecID)
        proSpecName = try c.decodeIfPresent(String.self, forKey: .proSpecName)
        proSystemDiskBytes = try c.decodeIfPresent(Int64.self, forKey: .proSystemDiskBytes)
    }
}

/// One GPU model inside a single region.
struct ModelSummary: Identifiable, Equatable {
    let gpuName: String
    let machines: [MarketMachine]

    var id: String { gpuName }
    var idleGPUs: Int { machines.reduce(0) { $0 + $1.gpuIdle } }
    var machineCount: Int { machines.count }
    /// A multi-card instance can only land on one machine, so this is what a clone can actually use.
    var bestSingleMachine: Int { machines.map(\.gpuIdle).max() ?? 0 }
    var cheapest: Double? { machines.compactMap(\.hourlyPrice).min() }
}

/// Everything rentable in one region right now: machines with at least one idle card, every model.
struct RegionSnapshot: Equatable {
    let regionSign: String
    let machines: [MarketMachine]
    let fetchedAt: Date

    var regionName: String { machines.first?.regionName ?? regionSign }
    /// Machines a new instance could land on. Everything shown as "available" is computed from these.
    var rentableMachines: [MarketMachine] { machines.filter(\.isRentable) }
    var idleMachines: [MarketMachine] { machines.filter(\.hasIdleGPU) }
    var idleGPUs: Int { idleMachines.reduce(0) { $0 + $1.gpuIdle } }

    /// Models, most idle cards first. Only rentable machines count.
    var models: [ModelSummary] {
        Dictionary(grouping: idleMachines, by: \.gpuName)
            .map { ModelSummary(gpuName: $0.key, machines: $0.value) }
            .sorted { ($0.idleGPUs, $1.gpuName) > ($1.idleGPUs, $0.gpuName) }
    }

    /// Catalog entries fill the table without changing the inventory used for alerts and orders.
    func displayModels(catalog: [GPUTypeStat], preferred: Set<String> = []) -> [ModelSummary] {
        let available = models.sorted {
            preferred.contains($0.gpuName) && !preferred.contains($1.gpuName)
        }
        var seen = Set(available.map { AutoDLAPI.normalizedGPUName($0.gpuName) })
        var empty: [ModelSummary] = []
        for type in catalog where !type.isCPUOnly {
            let key = AutoDLAPI.normalizedGPUName(type.name)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            empty.append(ModelSummary(gpuName: type.name, machines: []))
        }
        return available + empty.sorted { $0.gpuName < $1.gpuName }
    }

    func machine(withID id: String) -> MarketMachine? {
        guard !id.isEmpty else { return nil }
        return machines.first { $0.id.lowercased() == id.lowercased() }
    }
}

struct MarketSnapshot: Equatable {
    let rows: [MarketRow]
    let fetchedAt: Date

    /// Columns, busiest region first so the useful ones sit on the left.
    var regions: [MarketRegion] {
        var idleBySign: [String: Int] = [:]
        var nameBySign: [String: String] = [:]
        for machine in rows.flatMap(\.machines) {
            idleBySign[machine.regionSign, default: 0] += machine.gpuIdle
            nameBySign[machine.regionSign] = machine.regionName
        }
        return idleBySign
            .sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            .map { MarketRegion(sign: $0.key, name: nameBySign[$0.key] ?? $0.key) }
    }
}

struct RuleScanStatus: Equatable {
    var lastSuccess: Date?
    var lastError: String?

    var isStale: Bool { lastError != nil }
}

/// Market scan state. It only fetches while the market page is on screen, so it adds no background polling.
@MainActor
final class MarketStore: ObservableObject {
    @Published private(set) var snapshot: MarketSnapshot?
    @Published private(set) var isLoading = false
    @Published private(set) var watchlist: [String]
    @Published private(set) var regionSnapshots: [String: RegionSnapshot] = [:]
    @Published private(set) var regionErrors: [String: String] = [:]
    @Published private(set) var loadingRegions: Set<String> = []
    @Published private(set) var alertRules: [RegionAlertRule] = []
    @Published private(set) var consumedCloneSources: Set<String> = []
    @Published private(set) var cloneSourcesByRegion: [String: String] = [:]
    /// Every region pool AutoDL runs (public list); empty until the first load.
    @Published private(set) var regionCatalog: [CatalogRegion] = []
    /// Model counts per region pool, with models that have nothing idle.
    @Published private(set) var gpuTypesByRegion: [String: [GPUTypeStat]] = [:]
    @Published private(set) var gpuTypeErrors: [String: String] = [:]
    @Published private(set) var loadingGPUTypes: Set<String> = []
    /// Model counts across all region pools, for pickers that are not tied to one region.
    @Published private(set) var allGPUTypes: [GPUTypeStat] = []
    private var gpuTypesFetchedAt: [String: Date] = [:]
    private struct QueryContext: Equatable {
        let account: AutoDLAccount
        let chargeType: String
    }
    private var queryContext: QueryContext?
    private var queryVersion = 0
    private var regionRequests: [String: UUID] = [:]
    private var typeRequests: [String: UUID] = [:]

    func prepareContext(account: AutoDLAccount?, chargeType: String) {
        guard !isDemo else { return }
        let next = account.map { QueryContext(account: $0, chargeType: chargeType) }
        guard next != queryContext else { return }
        queryContext = next
        queryVersion += 1
        snapshot = nil
        regionSnapshots = [:]
        regionErrors = [:]
        gpuTypesByRegion = [:]
        gpuTypeErrors = [:]
        gpuTypesFetchedAt = [:]
        allGPUTypes = []
        loadingRegions = []
        loadingGPUTypes = []
        regionRequests = [:]
        typeRequests = [:]
        isLoading = false
    }

    func regionSign(for instance: AutoDLInstance) -> String {
        if !instance.regionSign.isEmpty { return canonicalSign(for: instance.regionSign) }
        guard instance.isPro, !instance.dataCenter.isEmpty,
              let sign = regionCatalog.first(where: { $0.dataCenter == instance.dataCenter })?.sign else { return "" }
        return canonicalSign(for: sign)
    }

    /// Rule id -> whether the next "has cards" observation should notify. Re-armed once the cards are gone,
    /// so a model that stays available is announced once, not on every scan.
    /// Machines that currently satisfy each rule, kept so the rule chips can show "现有 N 台".
    @Published private(set) var ruleHits: [String: [MarketMachine]] = [:]
    /// Per rule: when the background scan last succeeded and why the latest one failed, if it did. A failed scan
    /// keeps the old hits but they are no longer live, and the chips say so.
    @Published private(set) var ruleScanStatus: [String: RuleScanStatus] = [:]
    /// Machines the last scan of each region returned; big regions are polled less often.
    private var regionMachineCounts: [String: Int] = [:]
    private var armed: [String: Bool] = [:]
    /// While the background watcher runs it is the only thing that fires alerts, so two sources never disagree.
    private var watcherRunning = false
    /// Set by the app-wide "pause monitoring" switch: the background region scan idles and raises no alerts.
    var watchPaused = false {
        didSet { if watchPaused != oldValue { watchVersion += 1 } }
    }
    private var watchVersion = 0
    private var watchTask: Task<Void, Never>?
    private var regionWatchTasks: [String: Task<Void, Never>] = [:]
    private var onAlert: ((_ title: String, _ body: String, _ id: String) -> Void)?
    /// Runs the clone for a rule that just matched; returns whether one was really started.
    private var onClone: ((_ rule: RegionAlertRule, _ hits: [MarketMachine]) -> Bool)?
    /// Runs the creation of a fresh instance for a rule that just matched; returns whether one was really started.
    private var onCreate: ((_ rule: RegionAlertRule, _ hits: [MarketMachine]) -> Bool)?
    /// Rules each order key's last started order disarmed, so a failed order can put them back.
    private var spentCloneRules: [String: [RegionAlertRule]] = [:]
    /// Re-tries an order key still has: an order that loses the race for a card is retried a few times, never forever.
    private var cloneRetriesLeft: [String: Int] = [:]
    static let maxCloneAttempts = 3
    /// Region scan pace while a rule in it has auto-clone armed: a card is often gone within seconds.
    static let fastScanNanos: UInt64 = 1_000_000_000
    static let idleScanSeconds: TimeInterval = 25

    /// Names AutoDL uses in the `gpu_type_name` filter. The first five were seen in a live region query;
    /// the rest are common models whose exact spelling is unconfirmed (a wrong name just returns an empty row).
    /// Offered as suggestions, never added automatically.
    static let suggestions = [
        "RTX 6000D", "RTX 5090", "RTX 5090 D", "vGPU-48GB", "vGPU-32GB",
        "RTX 4090", "RTX 3090", "A100-SXM4-80GB", "H800"
    ]

    private static let defaultsKey = "hunao.market.watchlist"
    private static let rulesKey = "hunao.market.alertRules"
    private static let attemptsKey = "hunao.market.cloneAttemptsRemaining"
    private static let consumedSourcesKey = "hunao.market.consumedCloneSources"
    private static let cloneSourcesKey = "hunao.market.cloneSourcesByRegion"
    private let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")

    private let defaults: UserDefaults
    private let apiSession: URLSession?

    init(defaults: UserDefaults = .standard, session: URLSession? = nil) {
        self.defaults = defaults
        self.apiSession = session
        consumedCloneSources = Set(defaults.stringArray(forKey: Self.consumedSourcesKey) ?? [])
        cloneSourcesByRegion = defaults.dictionary(forKey: Self.cloneSourcesKey) as? [String: String] ?? [:]
        watchlist = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        cloneRetriesLeft = (defaults.dictionary(forKey: Self.attemptsKey) ?? [:]).compactMapValues {
            jsonInt($0).map { min(max($0, 0), Self.maxCloneAttempts) }
        }
        if let data = defaults.data(forKey: Self.rulesKey),
           let rules = try? JSONDecoder().decode([RegionAlertRule].self, from: data) {
            alertRules = rules
        }
        if isDemo {
            snapshot = Self.demoSnapshot()
            regionSnapshots = Self.demoRegions()
            regionCatalog = [
                CatalogRegion(sign: "beijing-b", name: "北京B区", dataCenter: "beijingDC2"),
                CatalogRegion(sign: "neimeng-a", name: "内蒙A区", dataCenter: "neimengDC3"),
                CatalogRegion(sign: "shanghai-a", name: "上海A区", dataCenter: "shanghaiDC1"),
                CatalogRegion(sign: "west-B", name: "西北B区", dataCenter: "westDC3"),
                CatalogRegion(sign: "west-E", name: "西北B区", dataCenter: "westDC3"),
                CatalogRegion(sign: "cq-A1", name: "重庆A区", dataCenter: "chongqingDC1")
            ]
            let demoTypes = [
                GPUTypeStat(name: "RTX 4090", idle: 4, total: 1352),
                GPUTypeStat(name: "RTX 5090", idle: 4, total: 2544),
                GPUTypeStat(name: "vGPU-48GB", idle: 4, total: 250),
                GPUTypeStat(name: "RTX 3080 Ti", idle: 6, total: 88),
                GPUTypeStat(name: "H800", idle: 0, total: 96),
                GPUTypeStat(name: "RTX PRO 6000", idle: 0, total: 351),
                GPUTypeStat(name: "A800-80GB-NVLink", idle: 0, total: 320)
            ]
            gpuTypesByRegion = ["beijing-b": demoTypes, "shanghai-a": [GPUTypeStat(name: "RTX 3090", idle: 3, total: 210)] + demoTypes.prefix(1)]
            allGPUTypes = demoTypes + [GPUTypeStat(name: "RTX 3090", idle: 3, total: 210)]
            alertRules = [
                RegionAlertRule(regionSign: "beijing-b", regionName: "北京B区", gpuName: "RTX 4090", minCards: 1),
                RegionAlertRule(regionSign: "beijing-b", regionName: "北京B区", gpuName: "RTX 5090", minCards: 4),
                RegionAlertRule(regionSign: "beijing-b", regionName: "北京B区", gpuName: "H800", minCards: 1),
                RegionAlertRule(regionSign: "shanghai-a", regionName: "上海A区", gpuName: "RTX 3090", minCards: 2)
            ]
        }
    }

    func setRegionCatalog(_ regions: [CatalogRegion]) {
        regionCatalog = regions
        normalizeRules()
    }

    // MARK: Region groups

    /// "西北B区" is four pools (west-B..E) that share a data center. People mean the whole thing when they say
    /// the region, so everything region-scoped covers every pool of the data center.
    func groupSigns(for sign: String) -> [String] {
        guard let center = regionCatalog.first(where: { $0.sign == sign })?.dataCenter, !center.isEmpty else {
            return [sign]
        }
        let signs = regionCatalog.filter { $0.dataCenter == center }.map(\.sign).sorted()
        return signs.isEmpty ? [sign] : signs
    }

    /// One key per data center: its first pool's sign. Snapshots, tabs and alert rules are all keyed by it.
    func canonicalSign(for sign: String) -> String {
        groupSigns(for: sign).first ?? sign
    }

    func groupName(for sign: String) -> String? {
        regionCatalog.first { $0.sign == sign }?.name
    }

    /// Rules saved before the region list was known are keyed by a single pool; move them to the data center.
    private func normalizeRules() {
        var seen = Set<String>()
        var changed = false
        var result: [RegionAlertRule] = []
        for rule in alertRules {
            let sign = canonicalSign(for: rule.regionSign)
            var migrated = rule
            migrated.regionSign = sign
            migrated.regionName = groupName(for: sign) ?? rule.regionName
            if migrated != rule { changed = true }
            if seen.insert(migrated.id).inserted {
                result.append(migrated)
            } else if let index = result.firstIndex(where: { $0.id == migrated.id }) {
                changed = true
                let previous = result[index]
                if !previous.autoOrder && migrated.autoOrder { result[index] = migrated }
                if previous.autoOrder && migrated.autoOrder
                    && (previous.cloneSourceID != migrated.cloneSourceID || previous.createAccountID != migrated.createAccountID
                        || previous.createImageUUID != migrated.createImageUUID || previous.createExpandGB != migrated.createExpandGB
                        || previous.proSpecID != migrated.proSpecID || previous.proSystemDiskBytes != migrated.proSystemDiskBytes) {
                    result[index].autoClone = false
                    result[index].cloneSourceID = nil
                    result[index].autoCreate = false
                    result[index].createAccountID = nil
                    result[index].createImageUUID = nil
                    result[index].createImageName = nil
                    result[index].createImageIsBase = false
                    result[index].createImageCUDA = ""
                    result[index].createExpandGB = 0
                    result[index].proSpecID = nil
                    result[index].proSpecName = nil
                    result[index].proSystemDiskBytes = nil
                    result[index].cloneAuthorizationID = UUID().uuidString
                }
                result[index].minCards = max(previous.minCards, migrated.minCards)
            }
        }
        if changed {
            alertRules = result
            persistRules()
        }
    }

    func loadRegionCatalogIfNeeded() async {
        guard !isDemo, regionCatalog.isEmpty else { return }
        if let regions = try? await AutoDLAPI.fetchRegionCatalog(session: apiSession), !Task.isCancelled {
            setRegionCatalog(regions)
        }
    }

    /// Global picker counts are independent of the dashboard's region scan.
    func loadCatalogIfNeeded(account: AutoDLAccount?) async {
        await loadRegionCatalogIfNeeded()
        guard !isDemo, !Task.isCancelled, let account, !account.token.isEmpty, !regionCatalog.isEmpty else { return }
        let version = queryVersion
        let key = "*"
        if let last = gpuTypesFetchedAt[key], Date().timeIntervalSince(last) < 600 { return }
        let api = AutoDLAPI(token: account.token, isSubAccount: account.isSubAccount, session: apiSession)
        if let types = try? await api.fetchGPUTypes(regionSigns: regionCatalog.map(\.sign)),
           !Task.isCancelled, version == queryVersion, queryContext == nil || queryContext?.account == account {
            allGPUTypes = types
            gpuTypesFetchedAt[key] = Date()
        }
    }

    func refreshGPUTypes(account: AutoDLAccount?, regionSign: String, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        guard !isDemo, let account, !account.token.isEmpty, !regionSign.isEmpty,
              force || !loadingGPUTypes.contains(regionSign) else { return }
        if !force, let last = gpuTypesFetchedAt[regionSign], Date().timeIntervalSince(last) < 120 { return }
        let version = queryVersion
        let requestID = UUID()
        typeRequests[regionSign] = requestID
        loadingGPUTypes.insert(regionSign)
        defer {
            if version == queryVersion, typeRequests[regionSign] == requestID {
                loadingGPUTypes.remove(regionSign)
                typeRequests[regionSign] = nil
            }
        }
        let api = AutoDLAPI(token: account.token, isSubAccount: account.isSubAccount, session: apiSession)
        do {
            let types = try await api.fetchGPUTypes(regionSigns: groupSigns(for: regionSign))
            guard !Task.isCancelled, version == queryVersion, typeRequests[regionSign] == requestID else { return }
            gpuTypesByRegion[regionSign] = types
            gpuTypeErrors[regionSign] = nil
            gpuTypesFetchedAt[regionSign] = Date()
        } catch {
            guard !Task.isCancelled, version == queryVersion, typeRequests[regionSign] == requestID else { return }
            gpuTypeErrors[regionSign] = error.localizedDescription
        }
    }

    /// Regions for the "other regions" picker: the full public list, plus any seen in scans.
    var knownRegions: [MarketRegion] {
        var names: [String: String] = [:]
        for region in regionCatalog {
            names[canonicalSign(for: region.sign)] = region.name
        }
        for machine in (snapshot?.rows.flatMap(\.machines) ?? []) {
            names[canonicalSign(for: machine.regionSign)] = names[canonicalSign(for: machine.regionSign)] ?? machine.regionName
        }
        for (sign, region) in regionSnapshots {
            names[sign] = names[sign] ?? region.regionName
        }
        return names.map { MarketRegion(sign: $0.key, name: $0.value) }.sorted { $0.sign < $1.sign }
    }

    /// Scans one whole region (all models). Only the focused region is polled, one query per page of 100 machines.
    func refreshRegion(account: AutoDLAccount?, regionSign: String, chargeType: String, force: Bool = false) async {
        guard !Task.isCancelled else { return }
        prepareContext(account: account, chargeType: chargeType)
        guard !isDemo, let account, !account.token.isEmpty, !regionSign.isEmpty,
              force || !loadingRegions.contains(regionSign)
        else { return }
        // The dashboard and the background watcher both call this; a fresh snapshot serves both.
        if !force, let last = regionSnapshots[regionSign]?.fetchedAt, Date().timeIntervalSince(last) < 10 { return }
        let version = queryVersion
        let requestID = UUID()
        regionRequests[regionSign] = requestID
        loadingRegions.insert(regionSign)
        defer {
            if version == queryVersion, regionRequests[regionSign] == requestID {
                loadingRegions.remove(regionSign)
                regionRequests[regionSign] = nil
            }
        }

        let api = AutoDLAPI(token: account.token, isSubAccount: account.isSubAccount, session: apiSession)
        do {
            let result = try await api.fetchRegionMachines(regionSigns: groupSigns(for: regionSign), chargeType: chargeType)
            guard !Task.isCancelled, version == queryVersion, regionRequests[regionSign] == requestID else { return }
            regionMachineCounts[regionSign] = result.machines.count
            ingest(regionSign: regionSign, machines: result.machines)
        } catch {
            guard !Task.isCancelled, version == queryVersion, regionRequests[regionSign] == requestID else { return }
            regionErrors[regionSign] = error.localizedDescription
        }
    }

    /// How long to wait before scanning this region again. A data center with many machines returns megabytes
    /// and takes seconds (about 1500 machines took 3.6 s), so it is polled gently.
    func suggestedScanInterval(for regionSign: String) -> UInt64 {
        (regionMachineCounts[regionSign] ?? 0) > 500 ? 60_000_000_000 : 20_000_000_000
    }

    func add(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !watchlist.contains(trimmed) else { return }
        watchlist.append(trimmed)
        persist()
    }

    func remove(_ name: String) {
        watchlist.removeAll { $0 == name }
        persist()
        if let snapshot {
            self.snapshot = MarketSnapshot(
                rows: snapshot.rows.filter { $0.gpuName != name },
                fetchedAt: snapshot.fetchedAt
            )
        }
    }

    /// Scans each model in turn (not in parallel) to stay gentle with AutoDL's rate limit.
    func refresh(account: AutoDLAccount?, gpuNames: [String], chargeType: String) async {
        guard !Task.isCancelled else { return }
        prepareContext(account: account, chargeType: chargeType)
        let version = queryVersion
        guard !isDemo, !isLoading, let account, !account.token.isEmpty, !gpuNames.isEmpty else { return }
        isLoading = true
        defer { if version == queryVersion { isLoading = false } }

        let api = AutoDLAPI(token: account.token, isSubAccount: account.isSubAccount, session: apiSession)
        var rows: [MarketRow] = []
        for name in gpuNames {
            if Task.isCancelled { return }
            do {
                let machines = try await api.fetchMarketMachines(gpuName: name, chargeType: chargeType)
                rows.append(MarketRow(gpuName: name, machines: machines, error: nil))
            } catch {
                rows.append(MarketRow(gpuName: name, machines: [], error: error.localizedDescription))
            }
        }
        guard !Task.isCancelled, version == queryVersion else { return }
        // Merge instead of replace: the dashboard scans only the target model, the market page scans them all.
        let scanned = Set(gpuNames)
        let kept = (snapshot?.rows ?? []).filter { !scanned.contains($0.gpuName) }
        snapshot = MarketSnapshot(rows: kept + rows, fetchedAt: Date())
    }

    private func persist() {
        // Demo mode must not leak its sample data into the real settings.
        guard !isDemo else { return }
        defaults.set(watchlist, forKey: Self.defaultsKey)
    }

    // MARK: Region alerts

    func rules(in regionSign: String) -> [RegionAlertRule] {
        alertRules.filter { $0.regionSign == regionSign }
    }

    func rule(regionSign: String, gpuName: String) -> RegionAlertRule? {
        alertRules.first { !$0.pro && $0.regionSign == regionSign && $0.gpuName == gpuName }
    }

    func proRule(regionSign: String, gpuName: String) -> RegionAlertRule? {
        alertRules.first { $0.pro && $0.regionSign == regionSign && $0.gpuName == gpuName }
    }

    /// Watches the Pro pool of the region's data center for `gpuName`. Notification only until a clone is armed.
    func addProRule(regionSign: String, regionName: String, gpuName: String, minCards: Int = 1) {
        let name = gpuName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sign = canonicalSign(for: regionSign)
        guard !name.isEmpty, !sign.isEmpty, proRule(regionSign: sign, gpuName: name) == nil else { return }
        var rule = RegionAlertRule(regionSign: sign, regionName: groupName(for: sign) ?? regionName,
                                   gpuName: name, minCards: max(minCards, 1))
        rule.pro = true
        alertRules.append(rule)
        persistRules()
    }

    /// The data center a region's Pro pool lives in.
    func dataCenter(for regionSign: String) -> String? {
        regionCatalog.first { $0.sign == regionSign && !$0.dataCenter.isEmpty }?.dataCenter
    }

    /// Arms the one-shot Pro clone of `sourceID` onto the rule's model with the reviewed spec and system disk.
    func setProAutoClone(id: String, sourceID: String, specID: Int, specName: String, systemDiskBytes: Int64, minCards: Int) {
        guard let index = alertRules.firstIndex(where: { $0.id == id && $0.pro }), specID > 0, systemDiskBytes > 0,
              !consumedCloneSources.contains(sourceID) else { return }
        clearCreate(at: index)
        alertRules[index].autoClone = true
        alertRules[index].cloneSourceID = sourceID
        alertRules[index].proSpecID = specID
        alertRules[index].proSpecName = specName
        alertRules[index].proSystemDiskBytes = systemDiskBytes
        alertRules[index].minCards = max(alertRules[index].minCards, minCards)
        alertRules[index].cloneAuthorizationID = UUID().uuidString
        armed[id] = true
        ruleHits[id] = nil
        cloneRetriesLeft[sourceID] = Self.maxCloneAttempts
        persistRules()
    }

    /// Whether the region's data center has a 容器实例Pro pool at all.
    func supportsPro(regionSign: String) -> Bool {
        dataCenter(for: regionSign).map(AutoDLAPI.proDataCenters.contains) ?? false
    }

    /// Arms the one-shot creation of a fresh Pro under `accountID` once the rule's model has `cards` idle cards in
    /// the data center's pool. No source instance is involved; the spec and image were reviewed when arming.
    func setProAutoCreate(
        id: String, accountID: String, imageUUID: String, imageName: String, imageIsBase: Bool, imageCUDA: String,
        specID: Int, specName: String, expandGB: Int, cards: Int
    ) {
        guard let index = alertRules.firstIndex(where: { $0.id == id && $0.pro }), specID > 0, !imageUUID.isEmpty,
              !accountID.isEmpty, cards > 0 else { return }
        clearCreate(at: index)
        alertRules[index].autoClone = false
        alertRules[index].cloneSourceID = nil
        alertRules[index].proSystemDiskBytes = nil
        alertRules[index].autoCreate = true
        alertRules[index].createAccountID = accountID
        alertRules[index].createImageUUID = imageUUID
        alertRules[index].createImageName = imageName
        alertRules[index].createImageIsBase = imageIsBase
        alertRules[index].createImageCUDA = imageCUDA
        alertRules[index].createExpandGB = max(expandGB, 0)
        alertRules[index].proSpecID = specID
        alertRules[index].proSpecName = specName
        alertRules[index].minCards = cards
        alertRules[index].cloneAuthorizationID = UUID().uuidString
        // Cards already free when the user arms it are ordered at the next scan, not only new ones.
        armed[id] = true
        ruleHits[id] = nil
        if let key = alertRules[index].orderKey { cloneRetriesLeft[key] = Self.maxCloneAttempts }
        persistRules()
    }

    func addRule(regionSign: String, regionName: String, gpuName: String, minCards: Int = 1) {
        let name = gpuName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sign = canonicalSign(for: regionSign)
        guard !name.isEmpty, !sign.isEmpty, rule(regionSign: sign, gpuName: name) == nil else { return }
        alertRules.append(RegionAlertRule(
            regionSign: sign,
            regionName: groupName(for: sign) ?? regionName,
            gpuName: name,
            minCards: minCards
        ))
        persistRules()
    }

    func removeRule(id: String) {
        alertRules.removeAll { $0.id == id }
        armed[id] = nil
        ruleHits[id] = nil
        ruleScanStatus[id] = nil
        persistRules()
    }

    /// Arms or disarms the one-shot auto-clone of `sourceID` for a rule.
    func setAutoClone(id: String, enabled: Bool, sourceID: String?) {
        guard let index = alertRules.firstIndex(where: { $0.id == id }) else { return }
        if enabled, let sourceID, consumedCloneSources.contains(sourceID) { return }
        if alertRules[index].pro && enabled { return }
        alertRules[index].autoClone = enabled && sourceID != nil
        alertRules[index].cloneSourceID = enabled ? sourceID : nil
        if !enabled {
            alertRules[index].proSpecID = nil
            alertRules[index].proSpecName = nil
            alertRules[index].proSystemDiskBytes = nil
        }
        alertRules[index].cloneAuthorizationID = UUID().uuidString
        if enabled, let sourceID {
            clearCreate(at: index)
            // Cards already free when the user arms it are cloned onto at the next scan, not only new ones.
            armed[id] = true
            cloneRetriesLeft[sourceID] = Self.maxCloneAttempts
        }
        persistRules()
    }

    /// A finished or uncertain task needs an explicit new-task action, even for a newly added GPU model.
    func beginCloneTask(sourceID: String) {
        disableAutoClones(sourceID: sourceID)
        consumedCloneSources.remove(sourceID)
        cloneRetriesLeft[sourceID] = Self.maxCloneAttempts
        persistRules()
    }

    func consumeCloneTask(sourceID: String) {
        consumedCloneSources.insert(sourceID)
        for index in alertRules.indices where alertRules[index].cloneSourceID == sourceID {
            alertRules[index].autoClone = false
        }
        persistRules()
    }

    func cloneSourceID(accountID: String, regionSign: String) -> String? {
        let prefix = "\(accountID)|"
        let sign = canonicalSign(for: regionSign)
        if let sourceID = cloneSourcesByRegion[prefix + sign] { return sourceID }
        // A source pinned before the catalog loaded must survive pool-to-data-center normalization.
        return cloneSourcesByRegion.keys.sorted().first {
            $0.hasPrefix(prefix) && canonicalSign(for: String($0.dropFirst(prefix.count))) == sign
        }.flatMap { cloneSourcesByRegion[$0] }
    }

    func setCloneSource(accountID: String, regionSign: String, sourceID: String) {
        cloneSourcesByRegion["\(accountID)|\(canonicalSign(for: regionSign))"] = sourceID
        guard !isDemo else { return }
        defaults.set(cloneSourcesByRegion, forKey: Self.cloneSourcesKey)
    }

    /// Arms or disarms the one-shot creation of a fresh instance for a rule. Arming needs an account and an image.
    func setAutoCreate(
        id: String, enabled: Bool, accountID: String? = nil,
        imageUUID: String? = nil, imageName: String? = nil, imageIsBase: Bool = false, imageCUDA: String = "",
        expandGB: Int = 0
    ) {
        guard let index = alertRules.firstIndex(where: { $0.id == id }) else { return }
        // A Pro create also needs a GPU spec; it is armed through `setProAutoCreate`.
        let arming = enabled && accountID != nil && !(imageUUID ?? "").isEmpty && !alertRules[index].pro
        if alertRules[index].pro && alertRules[index].createAccountID != nil {
            alertRules[index].proSpecID = nil
            alertRules[index].proSpecName = nil
        }
        clearCreate(at: index)
        alertRules[index].cloneAuthorizationID = UUID().uuidString
        if arming {
            alertRules[index].autoClone = false
            alertRules[index].cloneSourceID = nil
            alertRules[index].autoCreate = true
            alertRules[index].createAccountID = accountID
            alertRules[index].createImageUUID = imageUUID
            alertRules[index].createImageName = imageName
            alertRules[index].createImageIsBase = imageIsBase
            alertRules[index].createImageCUDA = imageCUDA
            alertRules[index].createExpandGB = max(expandGB, 0)
            // Cards already free when the user arms it are ordered at the next scan, not only new ones.
            armed[id] = true
            if let key = alertRules[index].orderKey { cloneRetriesLeft[key] = Self.maxCloneAttempts }
        }
        persistRules()
    }

    private func clearCreate(at index: Int) {
        alertRules[index].autoCreate = false
        alertRules[index].createAccountID = nil
        alertRules[index].createImageUUID = nil
        alertRules[index].createImageName = nil
        alertRules[index].createImageIsBase = false
        alertRules[index].createImageCUDA = ""
        alertRules[index].createExpandGB = 0
    }

    /// Whether the exact consent `rule` carries (clone source or create settings) is still the current one.
    func isCloneAuthorized(_ rule: RegionAlertRule) -> Bool {
        !watchPaused && alertRules.contains {
            $0.id == rule.id && $0.cloneSourceID == rule.cloneSourceID
                && $0.createAccountID == rule.createAccountID && $0.createImageUUID == rule.createImageUUID
                && $0.createExpandGB == rule.createExpandGB
                && $0.proSpecID == rule.proSpecID && $0.proSystemDiskBytes == rule.proSystemDiskBytes
                && $0.cloneAuthorizationID == rule.cloneAuthorizationID
        }
    }

    func hasAutoClone(sourceID: String) -> Bool {
        alertRules.contains { $0.autoClone && $0.cloneSourceID == sourceID }
    }

    func disableAutoClones(sourceID: String) {
        for rule in alertRules where rule.cloneSourceID == sourceID {
            setAutoClone(id: rule.id, enabled: false, sourceID: nil)
        }
        spentCloneRules[sourceID] = nil
    }

    /// Withdraws a rule's create opt-in, spent or not, so it can never order again without being re-armed.
    func disableAutoCreate(orderKey: String) {
        for rule in alertRules where rule.createAccountID != nil && rule.orderKey == orderKey {
            setAutoCreate(id: rule.id, enabled: false)
        }
        spentCloneRules[orderKey] = nil
    }

    func disableAutoCreates(accountID: String) {
        for rule in alertRules where rule.createAccountID == accountID {
            if let key = rule.orderKey { disableAutoCreate(orderKey: key) }
        }
    }

    /// Only the exact consent consumed by this attempt may be restored. A newer user choice always wins.
    @discardableResult
    func restoreAutoClone(for rule: RegionAlertRule) -> Int? {
        guard isCloneAuthorized(rule), let key = rule.orderKey,
              let left = cloneRetriesLeft[key], left > 0,
              let spent = spentCloneRules[key],
              spent.contains(where: { $0.cloneAuthorizationID == rule.cloneAuthorizationID }) else {
            return nil
        }
        for original in spent {
            guard let index = alertRules.firstIndex(where: {
                $0.id == original.id && $0.cloneAuthorizationID == original.cloneAuthorizationID
                    && $0.orderKey == key
            }) else { continue }
            alertRules[index].autoClone = original.autoClone
            alertRules[index].autoCreate = original.autoCreate
        }
        spentCloneRules[key] = nil
        persistRules()
        return left
    }

    func setMinCards(id: String, _ cards: Int) {
        guard let index = alertRules.firstIndex(where: { $0.id == id }) else { return }
        alertRules[index].minCards = cards
        alertRules[index].cloneAuthorizationID = UUID().uuidString
        armed[id] = true
        ruleHits[id] = nil
        ruleScanStatus[id] = nil
        persistRules()
    }

    /// Machines of the rule's model that could host a `minCards` instance right now.
    func matches(for rule: RegionAlertRule) -> [MarketMachine] {
        if let hits = ruleHits[rule.id] { return hits }
        if rule.pro { return [] }
        return (regionSnapshots[rule.regionSign]?.machines ?? [])
            .filter { $0.isRentable && $0.gpuName == rule.gpuName && $0.gpuIdle >= rule.minCards }
            .sorted { ($0.gpuIdle, $1.id) > ($1.gpuIdle, $0.id) }
    }

    private func persistRules() {
        guard !isDemo, let data = try? JSONEncoder().encode(alertRules) else { return }
        defaults.set(data, forKey: Self.rulesKey)
        defaults.set(cloneRetriesLeft, forKey: Self.attemptsKey)
        defaults.set(Array(consumedCloneSources).sorted(), forKey: Self.consumedSourcesKey)
    }

    /// Stores a fresh region scan and runs the alert rules against it.
    func ingest(regionSign: String, machines: [MarketMachine], at date: Date = Date()) {
        regionSnapshots[regionSign] = RegionSnapshot(regionSign: regionSign, machines: machines, fetchedAt: date)
        regionErrors[regionSign] = nil
        if !watcherRunning {
            evaluateRules(in: regionSign)
        }
    }

    /// Where fired alerts go. `startWatching` installs the real one; tests install a recorder.
    func setAlertHandler(_ handler: @escaping (_ title: String, _ body: String, _ id: String) -> Void) {
        onAlert = handler
    }

    /// Where a matching rule's clone goes. Tests install a recorder; the app routes it to the account monitor.
    func setCloneHandler(_ handler: @escaping (_ rule: RegionAlertRule, _ hits: [MarketMachine]) -> Bool) {
        onClone = handler
    }

    /// Where a matching rule's create goes. Tests install a recorder; the app routes it to the chosen account.
    func setCreateHandler(_ handler: @escaping (_ rule: RegionAlertRule, _ hits: [MarketMachine]) -> Bool) {
        onCreate = handler
    }

    /// Fires each rule of the region whose model just went from "no cards" to "has cards".
    private func evaluateRules(in regionSign: String) {
        for rule in rules(in: regionSign) where !rule.pro {
            let hits = (regionSnapshots[rule.regionSign]?.machines ?? [])
                .filter { $0.isRentable && $0.gpuName == rule.gpuName && $0.gpuIdle >= rule.minCards }
                .sorted { ($0.gpuIdle, $1.id) > ($1.gpuIdle, $0.id) }
            apply(rule, hits: hits)
        }
    }

    private func markScanFailed(_ rule: RegionAlertRule, _ error: Error) {
        let previous = ruleScanStatus[rule.id]
        ruleScanStatus[rule.id] = RuleScanStatus(lastSuccess: previous?.lastSuccess, lastError: error.localizedDescription)
    }

    /// Records what satisfies the rule and alerts when that goes from nothing to something.
    private func apply(_ rule: RegionAlertRule, hits: [MarketMachine], at date: Date = Date()) {
        guard !watchPaused else { return }
        ruleHits[rule.id] = hits
        ruleScanStatus[rule.id] = RuleScanStatus(lastSuccess: date, lastError: nil)
        if hits.isEmpty {
            armed[rule.id] = true
            return
        }
        if armed[rule.id] ?? true {
            armed[rule.id] = false
            let idle = hits.reduce(0) { $0 + $1.gpuIdle }
            let lines = hits.prefix(3).map { machine in
                "\(machine.alias) \(machine.gpuIdle)/\(machine.gpuNumber)"
                    + (machine.hourlyPrice.map { String(format: " ¥%.2f/h", $0) } ?? "")
            }
            let more = hits.count > 3 ? " 等 \(hits.count) 台" : ""
            if rule.pro {
                onAlert?(
                    "\(rule.regionName) Pro 有空闲 \(rule.gpuName)",
                    "Pro 资源池（数据中心合计）空闲 \(idle) 张，至少 \(rule.minCards) 张"
                        + (rule.autoClone ? "，正在自动克隆" : rule.autoCreate ? "，正在自动创建" : ""),
                    "hunao.region.\(rule.id)"
                )
            } else {
            onAlert?(
                "\(rule.regionName) 有空闲 \(rule.gpuName)",
                "\(hits.count) 台机器共 \(idle) 张空闲（单机至少 \(rule.minCards) 张）：\(lines.joined(separator: "，"))\(more)",
                "hunao.region.\(rule.id)"
            )
            }
        }

        // One-shot: the opt-in is spent as soon as a clone was really started, so a billed instance is never
        // ordered twice from a single arming.
        // Every other armed rule cloning the same source is spent with it, so seven armed models can never
        // order seven copies of one instance.
        // Read the rule afresh: a clone started for another model a moment ago may have spent this one's opt-in.
        // A create is keyed by its own rule, so it spends only itself.
        if let live = alertRules.first(where: { $0.id == rule.id }), live.autoOrder,
           let key = live.orderKey,
           (cloneRetriesLeft[key] ?? Self.maxCloneAttempts) > 0,
           (live.autoClone ? onClone?(live, hits) : onCreate?(live, hits)) == true {
            if let sourceID = live.cloneSourceID { consumedCloneSources.insert(sourceID) }
            let spent = alertRules.filter { $0.autoOrder && $0.orderKey == key }
            spentCloneRules[key] = spent
            cloneRetriesLeft[key] = (cloneRetriesLeft[key] ?? Self.maxCloneAttempts) - 1
            for index in alertRules.indices where alertRules[index].orderKey == key {
                // Keep the consent identity so a pending task can detect a later manual cancellation.
                alertRules[index].autoClone = false
                alertRules[index].autoCreate = false
            }
            persistRules()
        }
    }

    /// Clone / create queries use the ordering account and payg, and do not wait for the aggregate count query.
    func watchRegion(
        account: AutoDLAccount, regionSign: String, chargeType: String,
        accountForSource: @escaping @MainActor (String) -> AutoDLAccount?,
        accountForID: @escaping @MainActor (String) -> AutoDLAccount? = { _ in nil }
    ) async {
        let version = watchVersion
        let displayVersion = queryVersion
        let api = AutoDLAPI(token: account.token, isSubAccount: account.isSubAccount, session: apiSession)
        let signs = groupSigns(for: regionSign)
        let ordered = rules(in: regionSign).filter { !$0.pro }.sorted { $0.autoOrder && !$1.autoOrder }
        let proRules = rules(in: regionSign).filter(\.pro)
        // A region watched only for Pro needs no ordinary model counts.
        let typesTask: Task<[GPUTypeStat], Error>? = ordered.isEmpty ? nil
            : Task { try await api.fetchGPUTypes(regionSigns: signs) }
        if !proRules.isEmpty {
            await watchPro(proRules, account: account, regionSign: regionSign, version: version,
                           accountForSource: accountForSource, accountForID: accountForID)
        }
        await withTaskGroup(of: (RegionAlertRule, Result<[MarketMachine], Error>).self) { group in
            for rule in ordered {
                let owner = rule.autoClone ? rule.cloneSourceID.flatMap(accountForSource)
                    : rule.autoCreate ? rule.createAccountID.flatMap(accountForID) : account
                guard let owner, !owner.token.isEmpty else {
                    markScanFailed(rule, AutoDLError.unauthorized)
                    continue
                }
                let ruleAPI = AutoDLAPI(token: owner.token, isSubAccount: owner.isSubAccount, session: apiSession)
                group.addTask {
                    do {
                        if !rule.autoOrder, let typesTask {
                            let types = try await typesTask.value
                            if (types.first { $0.name == rule.gpuName }?.idle ?? 0) < rule.minCards {
                                return (rule, .success([]))
                            }
                        }
                        let machines = try await ruleAPI.fetchMarketMachines(
                            gpuName: rule.gpuName, chargeType: rule.autoOrder ? "payg" : chargeType, regionSigns: signs
                        )
                        return (rule, .success(machines))
                    } catch {
                        return (rule, .failure(error))
                    }
                }
            }
            for await (rule, result) in group {
                guard !watchPaused, version == watchVersion,
                      let current = alertRules.first(where: {
                          $0.id == rule.id && $0.cloneAuthorizationID == rule.cloneAuthorizationID
                      }) else { continue }
                switch result {
                case .success(let machines):
                    let hits = machines
                        .filter {
                            $0.isRentable && $0.gpuIdle >= current.minCards && $0.gpuName == current.gpuName
                                && signs.contains($0.regionSign)
                        }
                        .sorted { ($0.gpuIdle, $1.id) > ($1.gpuIdle, $0.id) }
                    apply(current, hits: hits)
                case .failure(let error):
                    markScanFailed(rule, error)
                }
            }
        }
        if let types = try? await typesTask?.value, !Task.isCancelled, version == watchVersion,
           displayVersion == queryVersion, queryContext == nil || queryContext?.account == account {
            gpuTypesByRegion[regionSign] = types
            gpuTypeErrors[regionSign] = nil
            gpuTypesFetchedAt[regionSign] = Date()
        }
    }

    /// One `/machine_pro/gpu_type` query per owning account covers every Pro rule of the data center. Pro has no
    /// per-host limit, so the data center's pool stands in as a single "machine" in the hits.
    private func watchPro(
        _ proRules: [RegionAlertRule], account: AutoDLAccount, regionSign: String, version: Int,
        accountForSource: @escaping @MainActor (String) -> AutoDLAccount?,
        accountForID: @escaping @MainActor (String) -> AutoDLAccount?
    ) async {
        guard let center = dataCenter(for: regionSign) else {
            for rule in proRules { markScanFailed(rule, AutoDLError.clonePrecondition("区域目录未加载，无法定位 Pro 数据中心")) }
            return
        }
        var owners: [String: (AutoDLAccount, [RegionAlertRule])] = [:]
        for rule in proRules {
            let owner = rule.autoClone ? rule.cloneSourceID.flatMap(accountForSource)
                : rule.autoCreate ? rule.createAccountID.flatMap(accountForID) : account
            guard let owner, !owner.token.isEmpty else {
                markScanFailed(rule, AutoDLError.unauthorized)
                continue
            }
            owners[owner.token, default: (owner, [])].1.append(rule)
        }
        for (owner, group) in owners.values {
            let api = AutoDLAPI(token: owner.token, isSubAccount: owner.isSubAccount, session: apiSession)
            let result: Result<[GPUTypeStat], Error>
            do { result = .success(try await api.fetchProGPUModels(dataCenter: center)) } catch { result = .failure(error) }
            for rule in group {
                guard !watchPaused, version == watchVersion,
                      let current = alertRules.first(where: {
                          $0.id == rule.id && $0.cloneAuthorizationID == rule.cloneAuthorizationID
                      }) else { continue }
                switch result {
                case .success(let types):
                    let key = AutoDLAPI.normalizedGPUName(current.gpuName)
                    let hits = types.filter { AutoDLAPI.normalizedGPUName($0.name) == key && $0.idle >= current.minCards }
                        .map { stat in
                            MarketMachine(id: "pro:\(center)", alias: "Pro 数据中心 \(center)", gpuName: current.gpuName,
                                          regionName: current.regionName, regionSign: current.regionSign,
                                          gpuNumber: stat.total, gpuIdle: stat.idle, hourlyPrice: nil)
                        }
                    apply(current, hits: hits)
                case .failure(let error):
                    markScanFailed(rule, error)
                }
            }
        }
    }

    /// Background scan of the regions that have rules, independent of which page is open.
    func startWatching(
        account: @escaping @MainActor () -> AutoDLAccount?,
        chargeType: @escaping @MainActor () -> String,
        accountForSource: @escaping @MainActor (String) -> AutoDLAccount?,
        accountForID: @escaping @MainActor (String) -> AutoDLAccount? = { _ in nil },
        onAlert: @escaping (_ title: String, _ body: String, _ id: String) -> Void
    ) {
        guard watchTask == nil, !isDemo else { return }
        self.onAlert = onAlert
        watcherRunning = true
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.watchPaused {
                    await self.loadCatalogIfNeeded(account: account())
                    let signs = Set(self.alertRules.map(\.regionSign))
                    for sign in Array(self.regionWatchTasks.keys) where !signs.contains(sign) {
                        self.regionWatchTasks.removeValue(forKey: sign)?.cancel()
                    }
                    for sign in signs where self.regionWatchTasks[sign] == nil {
                        self.regionWatchTasks[sign] = Task { [weak self] in
                            var lastScan = Date.distantPast
                            var failures = 0
                            while !Task.isCancelled {
                                guard let self else { return }
                                let rules = self.rules(in: sign)
                                let fast = rules.contains(where: \.autoOrder)
                                let fallback = account()
                                    ?? rules.compactMap { $0.cloneSourceID.flatMap(accountForSource) }.first
                                    ?? rules.compactMap { $0.createAccountID.flatMap(accountForID) }.first
                                if !self.watchPaused, let fallback,
                                   fast || Date().timeIntervalSince(lastScan) >= Self.idleScanSeconds {
                                    lastScan = Date()
                                    await self.watchRegion(
                                        account: fallback, regionSign: sign, chargeType: chargeType(),
                                        accountForSource: accountForSource, accountForID: accountForID
                                    )
                                    let failed = self.rules(in: sign).contains { self.ruleScanStatus[$0.id]?.lastError != nil }
                                    failures = failed ? min(failures + 1, 4) : 0
                                }
                                // Each region owns its delay: a slow/failing region cannot hold up another.
                                try? await Task.sleep(nanoseconds: Self.fastScanNanos << UInt64(failures))
                            }
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: Self.fastScanNanos)
            }
        }
    }

    // MARK: Demo

    private static func demoSnapshot() -> MarketSnapshot {
        func machines(_ gpu: String, _ region: String, _ sign: String, _ price: Double, _ idles: [Int], of total: Int = 8) -> [MarketMachine] {
            idles.enumerated().map { index, idle in
                MarketMachine(
                    id: "\(sign)-\(gpu)-\(index)",
                    alias: String(format: "%@%02d机", String(sign.prefix(1)).uppercased(), index + 1),
                    gpuName: gpu,
                    regionName: region,
                    regionSign: sign,
                    gpuNumber: total,
                    gpuIdle: idle,
                    hourlyPrice: price
                )
            }
        }
        return MarketSnapshot(
            rows: [
                MarketRow(
                    gpuName: "RTX 4090",
                    machines: machines("RTX 4090", "北京B区", "beijing-b", 2.28, [2, 1, 1])
                        + machines("RTX 4090", "西北B区", "west-B", 2.08, [6, 4, 3, 1])
                        + machines("RTX 4090", "重庆A区", "cq-A1", 2.18, [1]),
                    error: nil
                ),
                MarketRow(
                    gpuName: "RTX 5090",
                    machines: machines("RTX 5090", "西北B区", "west-B", 3.58, [1, 1])
                        + machines("RTX 5090", "内蒙A区", "neimeng-a", 3.68, [2]),
                    error: nil
                ),
                MarketRow(
                    gpuName: "A100-SXM4-80GB",
                    machines: machines("A100-SXM4-80GB", "内蒙A区", "neimeng-a", 7.98, [3, 1]),
                    error: nil
                ),
                MarketRow(gpuName: "RTX 3090", machines: [], error: nil)
            ],
            fetchedAt: Date()
        )
    }

    private static func demoRegions() -> [String: RegionSnapshot] {
        func region(_ sign: String, _ name: String, _ entries: [(String, String, Int, Int, Double)]) -> RegionSnapshot {
            // (machine id, model, idle, total, price)
            RegionSnapshot(
                regionSign: sign,
                machines: entries.map { id, model, idle, total, price in
                    MarketMachine(
                        id: id, alias: id.hasPrefix("seetacloud") ? "本机 \(id.suffix(2))" : "\(sign.prefix(2).uppercased())-\(id.suffix(3))",
                        gpuName: model, regionName: name, regionSign: sign,
                        gpuNumber: total, gpuIdle: idle, hourlyPrice: price
                    )
                },
                fetchedAt: Date()
            )
        }
        return [
            "beijing-b": region("beijing-b", "北京B区", [
                ("seetacloud-4090-07", "RTX 4090", 2, 8, 2.28),
                ("bj-4090-112", "RTX 4090", 1, 8, 2.28),
                ("bj-4090-118", "RTX 4090", 1, 8, 2.28),
                ("bj-5090-021", "RTX 5090", 3, 8, 3.58),
                ("bj-5090-024", "RTX 5090", 1, 8, 3.58),
                ("bj-v48-003", "vGPU-48GB", 4, 8, 1.78),
                ("bj-3080-210", "RTX 3080 Ti", 6, 8, 0.98)
            ]),
            "neimeng-a": region("neimeng-a", "内蒙A区", [
                ("bj-a100-9", "A100-SXM4-80GB", 3, 8, 7.98),
                ("nm-4090-044", "RTX 4090", 5, 8, 2.18),
                ("nm-4090-051", "RTX 4090", 2, 8, 2.18),
                ("nm-5090-007", "RTX 5090", 2, 8, 3.68)
            ]),
            "shanghai-a": region("shanghai-a", "上海A区", [
                ("sh-3090-310", "RTX 3090", 2, 8, 1.58),
                ("sh-3090-318", "RTX 3090", 1, 8, 1.58),
                ("sh-4090-071", "RTX 4090", 1, 8, 2.28)
            ])
        ]
    }
}
