import Foundation

struct AutoDLAPI {
    private let token: String
    private let session: URLSession
    let isSubAccount: Bool

    private static let baseURL = URL(string: "https://www.autodl.com/api/v1")!

    init(token: String, isSubAccount: Bool = false, session: URLSession? = nil) {
        self.token = token
        self.isSubAccount = isSubAccount
        if let session {
            self.session = session
            return
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        self.session = URLSession(configuration: configuration)
    }

    static func connect(
        token: String,
        preferSubAccount: Bool = false,
        session: URLSession? = nil
    ) async throws -> (api: AutoDLAPI, instances: [AutoDLInstance]) {
        let resolved: (api: AutoDLAPI, instances: [AutoDLInstance])
        let api = AutoDLAPI(token: token, isSubAccount: preferSubAccount, session: session)
        do {
            resolved = (api, try await api.fetchInstances())
        } catch AutoDLError.api(_, let message) where !preferSubAccount && message.contains("无当前资源访问权限") {
            let subAccountAPI = AutoDLAPI(token: token, isSubAccount: true, session: session)
            resolved = (subAccountAPI, try await subAccountAPI.fetchInstances())
        }
        // The account kind is settled on the regular list; Pro instances ride along when that list can be read.
        let pro = (try? await resolved.api.fetchProInstances(timeout: 8)) ?? []
        return (resolved.api, resolved.instances + pro)
    }

    func fetchInstances(timeout: TimeInterval? = nil) async throws -> [AutoDLInstance] {
        let body: [String: Any] = [
            "date_from": "",
            "date_to": "",
            "page_index": 1,
            "page_size": 100,
            "status": [],
            "charge_type": []
        ]
        let json = try await post(path: "/instance", body: body, timeout: timeout)
        guard let data = json["data"] as? [String: Any],
              let rawList = data["list"] as? [[String: Any]]
        else {
            if let data = json["data"] as? [[String: Any]] {
                return data.compactMap(AutoDLInstance.parse)
            }
            throw AutoDLError.invalidResponse
        }
        return rawList.compactMap(AutoDLInstance.parse)
    }

    /// The account's 容器实例Pro, as the console's Pro list (`/instance/pro`) shows them. Same body as the
    /// regular list. Only an explicit empty list means the account has no Pro instances.
    func fetchProInstances(timeout: TimeInterval? = nil) async throws -> [AutoDLInstance] {
        let rows = try await fetchProRows(timeout: timeout)
        let parsed = rows.compactMap(AutoDLInstance.parsePro)
        guard parsed.count == rows.count else { throw AutoDLError.invalidResponse }
        return parsed
    }

    /// Raw rows of the Pro list. The console's Pro clone dialog reads its source fields straight from these rows.
    func fetchProRows(timeout: TimeInterval? = nil) async throws -> [[String: Any]] {
        let body: [String: Any] = [
            "date_from": "",
            "date_to": "",
            "page_index": 1,
            "page_size": 100,
            "status": [],
            "charge_type": []
        ]
        let json = try await post(path: "/instance/pro", body: body, timeout: timeout)
        if let data = json["data"] as? [String: Any] {
            guard let rawList = data["list"] as? [[String: Any]] else { throw AutoDLError.invalidResponse }
            return rawList
        }
        if let list = json["data"] as? [[String: Any]] { return list }
        throw AutoDLError.invalidResponse
    }

    func fetchGPUStock(for instance: AutoDLInstance) async throws -> GPUStock {
        if instance.isPro { return try await fetchProStock(for: instance) }
        func stock(_ result: GPUStockParseResult?, incomplete: Bool = false) -> GPUStock {
            GPUStock(
                idleGPUs: result?.idleGPUs ?? 0,
                totalGPUs: result?.totalGPUs,
                machineID: instance.machineID,
                gpuName: instance.gpuName,
                requiredGPUs: instance.gpuCount,
                checkedAt: Date(),
                machineFound: result?.machineFound ?? false,
                instanceID: instance.id,
                incomplete: incomplete
            )
        }
        guard !instance.machineID.isEmpty else { return stock(nil) }

        // The target host can sit past the first page of a large region/model result, so keep paging until it is
        // found, the result set is exhausted, or the page cap is hit. A capped miss is reported as incomplete
        // rather than as "no free card".
        let pageSize = Self.stockPageSize
        var seen = 0
        for page in 1...Self.stockMaxPages {
            var body: [String: Any] = [
                "default_order": true,
                "gpu_idle_num": max(instance.gpuCount, 1),
                "page_index": page,
                "page_size": pageSize
            ]
            if !instance.gpuName.isEmpty {
                body["gpu_type_name"] = [instance.gpuName]
            }
            if !instance.regionSign.isEmpty {
                body["region_sign_list"] = [instance.regionSign]
            }
            if !instance.chargeType.isEmpty {
                body["charge_type"] = instance.chargeType
            }

            let json = try await post(path: "/user/machine/list", body: body)
            let result = Self.parseMachineStock(json: json, targetMachineID: instance.machineID)
            if result.machineFound { return stock(result) }

            seen += result.pageCount
            if let total = result.resultTotal {
                if seen >= total || result.pageCount == 0 { return stock(result) }
            } else if result.pageCount < pageSize {
                return stock(result)
            }
        }
        return stock(nil, incomplete: true)
    }

    /// A Pro instance boots onto any machine of its data center, so its stock is the data center's idle cards of
    /// its model, as the console's Pro create page reads them (`/machine_pro/gpu_type`). The console sends this
    /// request without the sub-account prefix even for sub-accounts.
    func fetchProStock(for instance: AutoDLInstance) async throws -> GPUStock {
        func stock(idle: Int, total: Int?, found: Bool) -> GPUStock {
            GPUStock(
                idleGPUs: max(0, idle),
                totalGPUs: total,
                machineID: instance.machineID,
                gpuName: instance.gpuName,
                requiredGPUs: instance.gpuCount,
                checkedAt: Date(),
                machineFound: found,
                instanceID: instance.id
            )
        }
        guard !instance.dataCenter.isEmpty else { return stock(idle: 0, total: nil, found: false) }
        let json = try await request(
            method: "POST", path: "/machine_pro/gpu_type",
            body: ["data_center_list": [instance.dataCenter]], subUserPrefix: false
        )
        guard let list = json["data"] as? [[String: Any]] else {
            if json["data"] is NSNull { return stock(idle: 0, total: nil, found: false) }
            throw AutoDLError.invalidResponse
        }
        let wanted = Self.normalizedGPUName(instance.gpuName)
        let match = list.first { row in
            [jsonString(row["gpu_type"]), jsonString(row["user_define_name"])]
                .compactMap { $0 }
                .contains { Self.normalizedGPUName($0) == wanted }
        }
        guard let match else { return stock(idle: 0, total: nil, found: false) }
        return stock(
            idle: jsonInt(match["gpu_idle_num"]) ?? 0,
            total: jsonInt(match["gpu_total_number"]),
            found: true
        )
    }

    /// "NVIDIA RTX PRO 6000" and "rtx pro 6000" name the same model.
    static func normalizedGPUName(_ name: String) -> String {
        var value = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("nvidia ") { value.removeFirst("nvidia ".count) }
        return value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static let stockPageSize = 100
    static let stockMaxPages = 10

    /// Every machine of one GPU model that has at least one idle card, across all regions.
    /// AutoDL rejects this query without a model filter (`DatabaseError`), so a model name is required.
    /// Only machines a new instance could land on are returned (see `MarketMachine.isRentable`).
    func fetchMarketMachines(gpuName: String, chargeType: String, regionSigns: [String] = []) async throws -> [MarketMachine] {
        var machines: [MarketMachine] = []
        var fetched = 0
        var page = 1
        while page <= 4 {
            var body: [String: Any] = [
                "default_order": true,
                "gpu_idle_num": 1,
                "page_index": page,
                "page_size": 500,
                "gpu_type_name": [gpuName]
            ]
            if !regionSigns.isEmpty {
                body["region_sign_list"] = regionSigns
            }
            if !chargeType.isEmpty {
                body["charge_type"] = chargeType
            }
            let json = try await post(path: "/user/machine/list", body: body)
            guard let data = json["data"] as? [String: Any],
                  let list = data["list"] as? [[String: Any]]
            else { throw AutoDLError.invalidResponse }

            fetched += list.count
            machines += list.compactMap(MarketMachine.parse).filter(\.hasIdleGPU)

            let total = jsonInt(data["result_total"]) ?? fetched
            if list.isEmpty || fetched >= total { break }
            page += 1
        }
        return machines
    }

    /// Every region pool AutoDL runs. Public: needs no login.
    static func fetchRegionCatalog(session: URLSession? = nil) async throws -> [CatalogRegion] {
        guard let url = URL(string: baseURL.absoluteString + "/common") else { throw AutoDLError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("HuNaoAutoDL/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20
        let data: Data
        do {
            (data, _) = try await (session ?? URLSession(configuration: .ephemeral)).data(for: request)
        } catch {
            throw AutoDLError.network(error.localizedDescription)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let list = payload["region_list"] as? [[String: Any]]
        else { throw AutoDLError.invalidResponse }
        return list.compactMap(CatalogRegion.parse)
    }

    /// Idle and total cards per GPU model across the given region pools, including models with nothing idle.
    /// Several pools in one request come back merged by model name. Requires login.
    func fetchGPUTypes(regionSigns: [String]) async throws -> [GPUTypeStat] {
        let json = try await post(path: "/machine/region/gpu_type", body: ["region_sign_list": regionSigns])
        guard json["data"] is [[String: Any]] else { throw AutoDLError.invalidResponse }
        return GPUTypeStat.parseList(json["data"])
    }

    /// Every machine in one region that has at least one idle card, all GPU models. Unlike the per-model query
    /// this needs no model name, so the region view can list whatever the region has.
    /// `regionSigns` is every pool of one data center. Returns the machines and how many pages that took.
    /// A page of 100 would need 15 requests for a big data center and silently miss machines past a page cap.
    func fetchRegionMachines(regionSigns: [String], chargeType: String) async throws -> (machines: [MarketMachine], pages: Int) {
        var machines: [MarketMachine] = []
        var page = 1
        // The server honours big pages (a 4-pool data center is ~1500 machines), so this is normally one request.
        while page <= 5 {
            var body: [String: Any] = [
                "default_order": true,
                "gpu_idle_num": 1,
                "page_index": page,
                "page_size": 2000,
                "region_sign_list": regionSigns
            ]
            if !chargeType.isEmpty {
                body["charge_type"] = chargeType
            }
            let json = try await post(path: "/user/machine/list", body: body)
            guard let data = json["data"] as? [String: Any],
                  let list = data["list"] as? [[String: Any]]
            else { throw AutoDLError.invalidResponse }

            machines += list.compactMap(MarketMachine.parse)

            let total = jsonInt(data["result_total"]) ?? machines.count
            if list.isEmpty || machines.count >= total { break }
            page += 1
        }
        return (machines, min(page, 5))
    }

    /// `noCard` boots without a GPU. The `non_gpu` payload is inferred from the `start_mode` value the instance
    /// list reports and is not documented, so the caller must verify the resulting `start_mode`.
    /// A Pro instance goes through `/instance/pro/power_on`, where the console sends an empty payload for a GPU
    /// boot and `non_gpu` for a no-card one.
    func powerOn(instanceUUID: String, noCard: Bool = false, isPro: Bool = false) async throws {
        let body: [String: Any] = [
            "instance_uuid": instanceUUID,
            "payload": noCard ? "non_gpu" : (isPro ? "" : "gpu")
        ]
        _ = try await post(path: isPro ? "/instance/pro/power_on" : "/instance/power_on", body: body)
    }

    func powerOff(instanceUUID: String, isPro: Bool = false) async throws {
        let body: [String: Any] = ["instance_uuid": instanceUUID]
        _ = try await post(path: isPro ? "/instance/pro/power_off" : "/instance/power_off", body: body)
    }

    /// The pieces of a source instance's image that a clone request repeats; `/instance/snapshot` is where the
    /// AutoDL console reads them before opening its own clone page.
    struct CloneImage {
        var baseImageUUID = ""
        var cgApplicationInfo: [String: Any] = [:]
    }

    func fetchCloneImage(instanceUUID: String) async throws -> CloneImage {
        let json = try await get(path: "/instance/snapshot", query: ["instance_uuid": instanceUUID])
        guard let data = json["data"] as? [String: Any],
              let image = data["image"] as? [String: Any]
        else { throw AutoDLError.invalidResponse }
        var result = CloneImage()
        // The console sends the public image's name only for public images; private / CodeWithGPU ones go by uuid.
        if jsonString(image["image_type"]) == "public" {
            result.baseImageUUID = jsonString(image["image_name"]) ?? ""
        }
        result.cgApplicationInfo = data["cg_application_info"] as? [String: Any] ?? [:]
        return result
    }

    /// Data disk (bytes) to ask for on the clone: always the source's own expansion, never less.
    static func cloneExpandBytes(source: AutoDLInstance, machine: MarketMachine) -> Int64? {
        source.expandDataDiskBytes
    }

    /// Whether `machine` can give the clone the same data disk the source has. A source without an expanded data
    /// disk fits anywhere; otherwise the machine must report an expansion limit that covers it. An unreported
    /// limit counts as "cannot confirm", so such a machine is not cloned onto.
    static func machineFitsCloneDisk(source: AutoDLInstance, machine: MarketMachine) -> Bool {
        guard let expansion = source.expandDataDiskBytes else { return false }
        return machineFits(expansion: expansion, machine: machine)
    }

    /// Whether `machine` can add `expansion` bytes of data disk. An unreported limit counts as "cannot confirm".
    static func machineFits(expansion: Int64, machine: MarketMachine) -> Bool {
        guard expansion >= 0 else { return false }
        guard expansion > 0 else { return true }
        guard let cap = machine.maxDataDiskExpand else { return false }
        return cap >= expansion
    }

    /// The request body of the console's "克隆实例" page, pay-as-you-go, system disk + data disk, sparse-file
    /// optimisation on. Mirrors the field names the console's own page sends.
    static func cloneBody(source: AutoDLInstance, image: CloneImage, machine: MarketMachine) throws -> [String: Any] {
        guard !source.isPro, let expand = cloneExpandBytes(source: source, machine: machine),
              machineFitsCloneDisk(source: source, machine: machine),
              machine.isRentable, machine.gpuIdle >= source.gpuCount else {
            throw AutoDLError.clonePrecondition("无法确认目标机器满足源实例的卡数和完整数据盘容量，不下单")
        }
        return [
            "instance_uuid": source.id,
            "instance_info": [
                "machine_id": machine.id,
                "charge_type": "payg",
                "req_gpu_amount": source.gpuCount,
                "base_image_uuid": image.baseImageUUID,
                "instance_name": "",
                "private_image_uuid": source.privateImageUUID,
                "reproduction_uuid": source.reproductionUUID,
                "cg_application_uuid": source.cgApplicationUUID,
                "cg_application_info": image.cgApplicationInfo,
                "expand_data_disk": expand,
                "copy_data_disk_after_clone": true,
                "keep_src_user_service_address_after_clone": false,
                "reproduction_id": source.reproductionID.map { $0 as Any } ?? NSNull(),
                "ft_sparse": true
            ] as [String: Any],
            "price_info": [
                "coupon_id_list": [String](),
                "machine_id": machine.id,
                "charge_type": "payg",
                "duration": 1,
                "num": source.gpuCount,
                "expand_data_disk": expand
            ] as [String: Any]
        ]
    }

    /// Orders a pay-as-you-go clone of `source` onto `machine` and returns the new instance's uuid.
    /// This creates a billed instance; callers must have an explicit opt-in from the user.
    func cloneInstance(source: AutoDLInstance, image: CloneImage, machine: MarketMachine) async throws -> String {
        let json = try await post(
            path: "/order/instance/clone/payg",
            body: try Self.cloneBody(source: source, image: image, machine: machine)
        )
        if let uuid = jsonString(json["data"]), !uuid.isEmpty { return uuid }
        if let data = json["data"] as? [String: Any], let uuid = jsonString(data["uuid"]), !uuid.isEmpty { return uuid }
        throw AutoDLError.invalidResponse
    }

    struct ProGPUSpec: Identifiable, Equatable {
        let id: Int
        let name: String
        let hourlyPrice: Double?
        var resources = ""
        /// The spec's memory range (`memory_size_from` ～ `memory_size_to`); nil when not reported.
        var memoryFrom: Int64?
        var memoryTo: Int64?

        var memoryLabel: String? {
            guard let memoryFrom, let memoryTo else { return nil }
            return memoryFrom == memoryTo ? AppFormat.storage(memoryFrom)
                : "\(AppFormat.storage(memoryFrom))～\(AppFormat.storage(memoryTo))"
        }

        /// A clone keeps the source's memory: both ranges must be known and identical.
        func sameMemory(as other: ProGPUSpec) -> Bool {
            memoryFrom != nil && memoryTo != nil && memoryFrom == other.memoryFrom && memoryTo == other.memoryTo
        }

        static func parse(_ row: [String: Any]) -> ProGPUSpec? {
            guard let id = jsonInt(row["id"]), id > 0, let name = jsonString(row["gpu_spec_name"]) else { return nil }
            let prices = row["gpu_spec_config_sku_info"] as? [[String: Any]] ?? []
            let price = prices.first { jsonString($0["type"]) == "payg" }.flatMap { jsonDouble($0["current_price"]) }
            let memFrom = jsonInt64(row["memory_size_from"]), memTo = jsonInt64(row["memory_size_to"])
            var resources = ""
            if let cpuFrom = jsonInt(row["cpu_num_from"]), let cpuTo = jsonInt(row["cpu_num_to"]), let memFrom, let memTo {
                resources = "\(cpuFrom)～\(cpuTo) 核 / \(AppFormat.storage(memFrom))～\(AppFormat.storage(memTo))"
            }
            return ProGPUSpec(id: id, name: name, hourlyPrice: price.map { $0 / 1000 }, resources: resources,
                              memoryFrom: memFrom, memoryTo: memTo)
        }
    }

    struct ProCloneSource {
        let instance: AutoDLInstance
        let systemDiskBytes: Int64
        let machineCUDA: Int
        let baseImageUUID: String
        let cgApplicationInfo: [String: Any]
        /// The source's GPU spec (`gpu_spec_config_id` of its list row); a clone keeps its memory.
        var specID: Int? = nil
    }

    /// The console's Pro clone dialog builds its order from the instance's list row (`additional_info`,
    /// `image_info`, disk sizes). `/instance/pro/snapshot` is only a config snapshot without uuid, status,
    /// card count or data center, so it cannot describe the source.
    func fetchProCloneSource(instanceUUID: String) async throws -> ProCloneSource {
        let rows = try await fetchProRows()
        guard let raw = rows.first(where: { jsonString($0["uuid"]) == instanceUUID }) else {
            throw AutoDLError.clonePrecondition("Pro 列表中找不到源实例，请刷新后重试")
        }
        guard let instance = AutoDLInstance.parsePro(raw), instance.id == instanceUUID,
              !instance.dataCenter.isEmpty,
              let cards = jsonInt(raw["req_gpu_amount"]), (1...4).contains(cards),
              let allocated = jsonInt64(raw["expand_system_disk_size"]),
              let initial = jsonInt64(raw["system_init_disk_size"]), initial > 0, allocated >= initial,
              let image = (raw["image_info"] ?? raw["image"]) as? [String: Any],
              let type = jsonString(image["image_type"]) else { throw AutoDLError.invalidResponse }
        let gib: Int64 = 1_073_741_824
        let extra = allocated - initial
        guard extra <= 500 * gib else { throw AutoDLError.clonePrecondition("Pro 系统盘容量超出可确认范围") }
        let disk = 30 * gib + ((extra + gib - 1) / gib) * gib
        guard disk >= (instance.systemDiskUsed ?? 0) else {
            throw AutoDLError.clonePrecondition("Pro 系统盘已用空间超过目标容量，不克隆")
        }
        let base = type == "public" ? (jsonString(image["image_name"]) ?? "") : ""
        guard !base.isEmpty || !instance.privateImageUUID.isEmpty || !instance.reproductionUUID.isEmpty
                || !instance.cgApplicationUUID.isEmpty else { throw AutoDLError.invalidResponse }
        let additional = raw["additional_info"] as? [String: Any]
        return ProCloneSource(instance: instance, systemDiskBytes: disk,
                              machineCUDA: jsonInt(additional?["machine_cuda_v"]) ?? 120,
                              baseImageUUID: base, cgApplicationInfo: raw["cg_application_info"] as? [String: Any] ?? [:],
                              specID: jsonInt(raw["gpu_spec_config_id"]).flatMap { $0 > 0 ? $0 : nil })
    }

    func fetchProGPUModels(dataCenter: String) async throws -> [GPUTypeStat] {
        guard !dataCenter.isEmpty else { throw AutoDLError.invalidResponse }
        let json = try await request(method: "POST", path: "/machine_pro/gpu_type",
                                     body: ["data_center_list": [dataCenter]], subUserPrefix: false)
        guard let rows = json["data"] as? [[String: Any]] else { throw AutoDLError.invalidResponse }
        return rows.compactMap { row in
            guard let name = jsonString(row["gpu_type"]), !name.isEmpty,
                  let total = jsonInt(row["gpu_total_number"]), total > 0 else { return nil }
            return GPUTypeStat(name: name, idle: max(0, jsonInt(row["gpu_idle_num"]) ?? 0), total: total)
        }
    }

    func fetchProGPUSpecs(gpuName: String) async throws -> [ProGPUSpec] {
        // The spec list is `/machine_pro/gpu_spec_config` (console pay-type picker), outside the sub-user prefix.
        // `/machine_pro/get/gpu_spec_config` only looks up one spec by `{id}` and rejects `gpu_name`.
        let json = try await request(method: "POST", path: "/machine_pro/gpu_spec_config",
                                     body: ["gpu_name": gpuName, "charge_type": "payg"], subUserPrefix: false)
        guard let rows = json["data"] as? [[String: Any]] else { throw AutoDLError.invalidResponse }
        return rows.compactMap(ProGPUSpec.parse)
    }

    /// One spec by id, as the console's Pro "change config" dialog reads it. Sub-accounts use the instance path.
    func fetchProGPUSpec(id: Int) async throws -> ProGPUSpec {
        let json = isSubAccount
            ? try await post(path: "/instance/pro/get/gpu_spec_config", body: ["id": id])
            : try await request(method: "POST", path: "/machine_pro/get/gpu_spec_config", body: ["id": id], subUserPrefix: false)
        guard let row = json["data"] as? [String: Any], let spec = ProGPUSpec.parse(row), spec.id == id else {
            throw AutoDLError.invalidResponse
        }
        return spec
    }

    /// The spec the source Pro runs with, memory included: looked up in its model's list, else by id.
    func fetchProSourceSpec(source: ProCloneSource) async throws -> ProGPUSpec {
        guard let id = source.specID else {
            throw AutoDLError.clonePrecondition("读不到源实例的 Pro 规格，无法保证新实例内存一致，请刷新后重试")
        }
        if let listed = try? await fetchProGPUSpecs(gpuName: source.instance.gpuName).first(where: { $0.id == id }),
           listed.memoryFrom != nil {
            return listed
        }
        let spec = try await fetchProGPUSpec(id: id)
        guard spec.memoryFrom != nil, spec.memoryTo != nil else {
            throw AutoDLError.clonePrecondition("读不到源实例规格的内存大小，无法保证新实例内存一致")
        }
        return spec
    }

    /// Mirrors the console's Pro clone dialog. Pro copies its system disk and is scheduled by GPU spec.
    static func proCloneBody(source: ProCloneSource, specID: Int) throws -> [String: Any] {
        let instance = source.instance
        guard instance.isPro, instance.state == .stopped, !instance.dataCenter.isEmpty, specID > 0,
              (1...4).contains(instance.gpuCount), source.systemDiskBytes >= 30 * 1_073_741_824 else {
            throw AutoDLError.clonePrecondition("Pro 克隆需要已关机的源实例和有效的 GPU 规格")
        }
        return [
            "instance_uuid": instance.id,
            "instance_info": [
                "charge_type": "payg", "req_gpu_amount": instance.gpuCount,
                "base_image_uuid": source.baseImageUUID, "private_image_uuid": instance.privateImageUUID,
                "reproduction_uuid": instance.reproductionUUID, "cg_application_uuid": instance.cgApplicationUUID,
                "cg_application_info": source.cgApplicationInfo, "data_center_list": [instance.dataCenter],
                "machine_cuda_v": source.machineCUDA, "instance_name": "", "reproduction_id": 0,
                "expand_system_disk": source.systemDiskBytes, "expand_data_disk": 0,
                "copy_data_disk_after_clone": false, "keep_src_user_service_address_after_clone": false,
                "gpu_spec_info": ["id": specID]
            ] as [String: Any],
            "price_info": [
                "coupon_id_list": [String](), "charge_type": "payg", "duration": 1,
                "num": instance.gpuCount, "expand_system_disk": source.systemDiskBytes,
                "gpu_spec_info": ["id": specID]
            ] as [String: Any]
        ]
    }

    func cloneProInstance(source: ProCloneSource, specID: Int) async throws -> String {
        let json = try await post(path: "/order/instance/pro/clone/payg", body: Self.proCloneBody(source: source, specID: specID))
        let uuid = jsonString(json["data"]) ?? (json["data"] as? [String: Any]).flatMap { jsonString($0["uuid"]) }
        guard let uuid, uuid.lowercased().hasPrefix("pro-") else { throw AutoDLError.invalidResponse }
        return uuid
    }

    /// Data centers that offer 容器实例Pro; the console's Pro create page lists only these.
    static let proDataCenters: Set<String> = ["westDC3", "beijingDC2"]

    /// The console's "支持CUDA 大于等于" choices on the Pro create page (×10).
    static let proCUDAOptions = [111, 113, 116, 117, 118, 120, 121, 122, 124, 126, 128, 130]

    /// The lowest driver CUDA a Pro host must support to run an image built for `imageCUDA`: the smallest console
    /// choice not below it. Unknown → the console's default 12.0.
    static func proMachineCUDA(imageCUDA: String) -> Int {
        guard let value = Double(imageCUDA.trimmingCharacters(in: .whitespaces)), value > 0 else { return 120 }
        let needed = Int((value * 10).rounded())
        return proCUDAOptions.first { $0 >= needed } ?? proCUDAOptions.last!
    }

    /// Mirrors the console's Pro "创建实例" page (`/order/instance/pro/create/payg`): scheduled onto any host of the
    /// data center by GPU spec; the system disk is 30 GB plus `expandGB`. There is no data disk on Pro.
    static func proCreateBody(
        dataCenter: String, specID: Int, gpuCount: Int, imageUUID: String, imageIsBase: Bool,
        machineCUDA: Int, expandGB: Int
    ) throws -> [String: Any] {
        guard proDataCenters.contains(dataCenter), specID > 0, (1...8).contains(gpuCount), !imageUUID.isEmpty,
              (0...500).contains(expandGB), proCUDAOptions.contains(machineCUDA) else {
            throw AutoDLError.clonePrecondition("Pro 创建需要有效的数据中心、GPU 规格、卡数和镜像")
        }
        let disk = Int64(30 + expandGB) * 1_073_741_824
        return [
            "instance_info": [
                "charge_type": "payg", "req_gpu_amount": gpuCount, "instance_name": "",
                "machine_cuda_v": machineCUDA, "data_center_list": [dataCenter],
                "expand_system_disk": disk, "gpu_spec_info": ["id": specID],
                "base_image_uuid": imageIsBase ? imageUUID : "",
                "private_image_uuid": imageIsBase ? "" : imageUUID,
                "reproduction_uuid": "", "reproduction_id": 0, "cg_application_uuid": "",
                "cg_application_info": [
                    "image_id": 0, "app_name": "", "current_version": "", "current_version_id": 0, "image_name": "",
                    "logo": "", "author": "", "author_avatar": "", "start_command": ""
                ] as [String: Any]
            ] as [String: Any],
            "price_info": [
                "coupon_id_list": [String](), "charge_type": "payg", "duration": 1, "num": gpuCount,
                "expand_system_disk": disk, "gpu_spec_info": ["id": specID]
            ] as [String: Any]
        ]
    }

    /// Orders a fresh pay-as-you-go Pro instance and returns its uuid. Creates a billed instance.
    func createProInstance(
        dataCenter: String, specID: Int, gpuCount: Int, imageUUID: String, imageIsBase: Bool,
        machineCUDA: Int, expandGB: Int
    ) async throws -> String {
        let body = try Self.proCreateBody(dataCenter: dataCenter, specID: specID, gpuCount: gpuCount, imageUUID: imageUUID,
                                          imageIsBase: imageIsBase, machineCUDA: machineCUDA, expandGB: expandGB)
        let json = try await post(path: "/order/instance/pro/create/payg", body: body)
        let uuid = jsonString(json["data"]) ?? (json["data"] as? [String: Any]).flatMap { jsonString($0["uuid"]) }
        guard let uuid, !uuid.isEmpty else { throw AutoDLError.invalidResponse }
        return uuid
    }

    /// One of the account's saved images ("我的镜像"), as the console's create page lists them.
    struct PrivateImage: Identifiable, Equatable {
        let id: String
        let name: String
        let cuda: String
        /// Region the image is stored in; creating there is faster, elsewhere it is copied first.
        let storageRegion: String

        static func parse(_ raw: [String: Any]) -> PrivateImage? {
            guard let uuid = jsonString(raw["image_uuid"]) else { return nil }
            return PrivateImage(
                id: uuid,
                name: jsonString(raw["name"]) ?? uuid,
                cuda: jsonString(raw["cuda_v"]) ?? "",
                storageRegion: jsonString(raw["storage_oss_sign"]) ?? ""
            )
        }
    }

    /// The account's private images, unfiltered by chip / CPU architecture (the console narrows them to the
    /// chosen machine's; every rule here targets one NVIDIA model, so the list is left whole).
    func fetchPrivateImages() async throws -> [PrivateImage] {
        let json = try await post(path: "/image/private/get", body: ["cpu_arch": [String](), "chip_corp": [String]()])
        guard let list = json["data"] as? [[String: Any]] else {
            if json["data"] is NSNull { return [] }
            throw AutoDLError.invalidResponse
        }
        return list.compactMap(PrivateImage.parse)
    }

    /// One leaf of the console's "基础镜像" picker: framework / version / Python (with Ubuntu) / CUDA.
    struct BaseImage: Identifiable, Equatable {
        let id: String
        let framework: String
        let frameworkVersion: String
        /// As AutoDL labels it, e.g. "3.12(ubuntu22.04)".
        let pythonLabel: String
        let cuda: String
        var isDesktop = false

        var python: String { pythonLabel.components(separatedBy: "(").first ?? pythonLabel }
        var ubuntu: String {
            guard let range = pythonLabel.range(of: "ubuntu", options: .caseInsensitive) else { return "" }
            return String(pythonLabel[range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: ") "))
        }
        var displayName: String {
            "\(framework) \(frameworkVersion) · Python \(python)\(ubuntu.isEmpty ? "" : " · Ubuntu \(ubuntu)") · CUDA \(cuda)"
        }

        /// Flattens AutoDL's tree (`label` to show, `label_name` a string on inner nodes and the image on leaves).
        /// Only NVIDIA x86 images of `framework` are kept: every rule targets an NVIDIA model.
        static func parseTree(_ data: Any?, framework: String) -> [BaseImage] {
            guard let roots = data as? [[String: Any]] else { return [] }
            func label(_ node: [String: Any]) -> String { jsonString(node["label"]) ?? jsonString(node["label_name"]) ?? "" }
            func children(_ node: [String: Any]) -> [[String: Any]] { node["children"] as? [[String: Any]] ?? [] }
            var result: [BaseImage] = []
            for root in roots where label(root).caseInsensitiveCompare(framework) == .orderedSame {
                for version in children(root) {
                    for python in children(version) {
                        for leaf in children(python) {
                            guard let image = leaf["label_name"] as? [String: Any], let uuid = jsonString(image["uuid"]) else { continue }
                            let chip = jsonString(image["chip_corp"]) ?? "nvidia"
                            let arch = jsonString(image["cpu_arch"]) ?? "x86"
                            guard chip == "nvidia", arch == "x86" else { continue }
                            result.append(BaseImage(
                                id: uuid, framework: label(root), frameworkVersion: label(version), pythonLabel: label(python),
                                cuda: jsonString(image["v"]) ?? label(leaf), isDesktop: jsonBool(image["is_desktop"]) ?? false
                            ))
                        }
                    }
                }
            }
            return result
        }
    }

    /// AutoDL's public base images of one framework (the console's "基础镜像" cascade).
    func fetchBaseImages(framework: String = "PyTorch") async throws -> [BaseImage] {
        let json = try await post(path: "/image/all", body: ["cpu_arch": [String](), "chip_corp": [String]()])
        guard json["data"] is [[String: Any]] else { throw AutoDLError.invalidResponse }
        return BaseImage.parseTree(json["data"], framework: framework)
    }

    /// Whether the machine's driver can run an image built for `cuda`. The console refuses the same pairs
    /// ("镜像的CUDA版本高于主机支持的最高CUDA版本，将导致无法开机"); an unreported version on either side passes, as there.
    static func machineRuns(cuda: String, machine: MarketMachine) -> Bool {
        guard let needed = Double(cuda), let highest = machine.highestCUDA, highest > 0 else { return true }
        return highest >= needed
    }

    /// The request body of the console's "创建实例" page, pay-as-you-go, for a base image or a private one.
    /// Mirrors the field names that page sends.
    static func createBody(
        machine: MarketMachine, gpuCount: Int, imageUUID: String, imageIsBase: Bool = false, expansion: Int64
    ) throws -> [String: Any] {
        guard gpuCount > 0, !imageUUID.isEmpty, machine.isRentable, machine.gpuIdle >= gpuCount,
              machineFits(expansion: expansion, machine: machine) else {
            throw AutoDLError.clonePrecondition("无法确认目标机器满足卡数和数据盘扩容量，不下单")
        }
        return [
            "instance_info": [
                "machine_id": machine.id,
                "charge_type": "payg",
                "req_gpu_amount": gpuCount,
                "base_image_uuid": imageIsBase ? imageUUID : "",
                "private_image_uuid": imageIsBase ? "" : imageUUID,
                "reproduction_uuid": "",
                "cg_application_uuid": "",
                "cg_application_info": [
                    "image_name": "", "current_version_id": 0, "current_version": "", "image_id": 0
                ] as [String: Any],
                "instance_name": "",
                "expand_data_disk": expansion,
                "reproduction_id": 0
            ] as [String: Any],
            "price_info": [
                "coupon_id_list": [String](),
                "machine_id": machine.id,
                "charge_type": "payg",
                "duration": 1,
                "num": gpuCount,
                "expand_data_disk": expansion
            ] as [String: Any]
        ]
    }

    /// Orders a fresh pay-as-you-go instance on `machine` and returns its uuid.
    /// This creates a billed instance; callers must have an explicit opt-in from the user.
    func createInstance(
        machine: MarketMachine, gpuCount: Int, imageUUID: String, imageIsBase: Bool = false, expansion: Int64
    ) async throws -> String {
        let json = try await post(
            path: "/order/instance/create/payg",
            body: try Self.createBody(
                machine: machine, gpuCount: gpuCount, imageUUID: imageUUID, imageIsBase: imageIsBase, expansion: expansion
            )
        )
        if let uuid = jsonString(json["data"]), !uuid.isEmpty { return uuid }
        if let data = json["data"] as? [String: Any], let uuid = jsonString(data["uuid"]), !uuid.isEmpty { return uuid }
        throw AutoDLError.invalidResponse
    }

    func instanceExists(uuid: String) async throws -> Bool {
        let json = try await get(path: "/instance/exist", query: ["instance_uuid": uuid])
        if let flag = json["data"] as? Bool { return flag }
        return (jsonInt(json["data"]) ?? 0) != 0
    }

    func fetchBalance() async throws -> AccountBalance {
        let json = try await get(path: "/wallet")
        guard let data = json["data"] as? [String: Any] else {
            throw AutoDLError.invalidResponse
        }

        // AutoDL 钱包接口以千分之一元为单位返回金额。
        let cash = (jsonDouble(data["assets"]) ?? jsonDouble(data["balance"]) ?? 0) / 1000
        let blocked = (jsonDouble(data["blocked_asset"]) ?? jsonDouble(data["blocked_assets"]) ?? 0) / 1000
        let voucher = (jsonDouble(data["voucher_balance"]) ?? jsonDouble(data["voucher"]) ?? 0) / 1000
        return AccountBalance(
            cash: cash,
            blocked: blocked,
            voucher: voucher,
            paymentMethod: jsonString(data["payment_method"]),
            fetchedAt: Date()
        )
    }

    func fetchBills(from start: Date, to end: Date) async throws -> [BillRecord] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = AppTime.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        let dateFrom = formatter.string(from: start)
        let dateTo = formatter.string(from: end)

        var records: [BillRecord] = []
        var seen = Set<String>()
        var page = 1
        // 每小时结算一条流水，30 天最多约 720 条，分页取完。
        while page <= 6 {
            let body: [String: Any] = [
                "order_uuid": "",
                "sub_name": "",
                "date_from": dateFrom,
                "date_to": dateTo,
                "page_index": page,
                "page_size": 500,
                "bill_type": ""
            ]
            let json = try await post(path: "/bill/list", body: body)
            guard let data = json["data"] as? [String: Any],
                  let list = data["list"] as? [[String: Any]]
            else { throw AutoDLError.invalidResponse }

            for item in list {
                if let record = BillRecord.parse(item), seen.insert(record.id).inserted {
                    records.append(record)
                }
            }

            let total = jsonInt(data["result_total"]) ?? records.count
            if list.isEmpty || records.count >= total { break }
            page += 1
        }
        return records
    }

    private func get(path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        try await request(method: "GET", path: path, query: query, body: nil)
    }

    private func post(path: String, body: [String: Any], timeout: TimeInterval? = nil) async throws -> [String: Any] {
        try await request(method: "POST", path: path, body: body, timeout: timeout)
    }

    private func request(
        method: String,
        path: String,
        query: [String: String] = [:],
        body: [String: Any]?,
        timeout: TimeInterval? = nil,
        subUserPrefix: Bool = true
    ) async throws -> [String: Any] {
        let accountPath = isSubAccount && subUserPrefix ? "/sub_user" + path : path
        guard var components = URLComponents(string: Self.baseURL.absoluteString + accountPath) else {
            throw AutoDLError.invalidResponse
        }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components.url else {
            throw AutoDLError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = max(0.01, min(timeout, 20)) }
        request.setValue(token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("HuNaoAutoDL/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AutoDLError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AutoDLError.invalidResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            throw AutoDLError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AutoDLError.http(status: http.statusCode)
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AutoDLError.invalidResponse
        }

        guard let code = jsonString(json["code"]) else { throw AutoDLError.invalidResponse }
        let message = jsonString(json["msg"]) ?? jsonString(json["message"]) ?? ""
        let success = code == "Success" || code == "success" || code == "0"
        guard success else {
            let error = AutoDLError.api(code: code, message: message)
            if error.isAuthFailure { throw AutoDLError.unauthorized }
            throw error
        }
        return json
    }

    private static func parseMachineStock(
        json: [String: Any],
        targetMachineID: String
    ) -> GPUStockParseResult {
        var machines: [[String: Any]] = []
        var resultTotal: Int?
        if let data = json["data"] as? [String: Any] {
            resultTotal = jsonInt(data["result_total"])
            if let list = data["list"] as? [[String: Any]] {
                machines = list
            } else if let list = data["machines"] as? [[String: Any]] {
                machines = list
            } else {
                machines = [data]
            }
        } else if let list = json["data"] as? [[String: Any]] {
            machines = list
        }

        let normalizedTarget = targetMachineID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let target = machines.first { machine in
            let raw = jsonString(machine["machine_id"])
                ?? jsonString(machine["machine_uuid"])
                ?? jsonString(machine["id"])
                ?? ""
            return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTarget
        }

        guard let target else {
            return GPUStockParseResult(
                idleGPUs: 0,
                totalGPUs: nil,
                machineFound: false,
                pageCount: machines.count,
                resultTotal: resultTotal
            )
        }

        let idle = jsonInt(target["gpu_idle_num"])
            ?? jsonInt(target["idle_gpu_num"])
            ?? jsonInt(target["gpu_idle_count"])
            ?? 0
        let explicitTotal = jsonInt(target["gpu_all_num"])
            ?? jsonInt(target["gpu_total_num"])
            ?? jsonInt(target["total_gpu_num"])
        let possibleTotal = jsonInt(target["gpu_num"])
        let total = explicitTotal ?? possibleTotal.map { max($0, idle) }

        return GPUStockParseResult(
            idleGPUs: max(0, idle),
            totalGPUs: total,
            machineFound: true,
            pageCount: machines.count
        )
    }
}
