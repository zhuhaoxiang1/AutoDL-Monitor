import SwiftUI

struct ProCloneSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var monitor: AccountMonitor
    @ObservedObject var market: MarketStore
    let sourceID: String
    /// Set when arming a Pro rule's auto-clone: the GPU model is the rule's, and confirming arms instead of ordering.
    var armRule: RegionAlertRule? = nil

    @State private var source: AutoDLAPI.ProCloneSource?
    @State private var models: [GPUTypeStat] = []
    @State private var specs: [AutoDLAPI.ProGPUSpec] = []
    /// The source's own spec; only target specs with the same memory are offered.
    @State private var sourceSpec: AutoDLAPI.ProGPUSpec?
    @State private var sourceSpecError: String?
    @State private var gpuName = ""
    @State private var specID = 0
    @State private var loading = true
    @State private var loadingSpecs = false
    @State private var error: String?
    @State private var specError: String?
    @State private var reloads = 0
    @State private var confirming = false

    private static let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")
    private var selectedSpec: AutoDLAPI.ProGPUSpec? { specs.first { $0.id == specID } }
    /// Target specs the clone may use: same memory as the source.
    private var sameMemorySpecs: [AutoDLAPI.ProGPUSpec] {
        guard let sourceSpec else { return [] }
        return specs.filter { $0.sameMemory(as: sourceSpec) }
    }
    private var memoryBlock: String? {
        if let sourceSpecError { return sourceSpecError }
        guard let sourceSpec, !loadingSpecs, specError == nil, !specs.isEmpty else { return nil }
        return sameMemorySpecs.isEmpty
            ? "\(gpuName) 没有内存为 \(sourceSpec.memoryLabel ?? "—") 的规格，无法保持与源实例相同的内存，请换一个型号" : nil
    }
    private var blockReason: String? {
        Self.isDemo ? nil : monitor.proCloneBlockReason(sourceID: sourceID, requireStopped: armRule == nil)
    }
    /// Like the console, a running source is not read at all: only the power-off hint shows until it stops.
    private var sourceStopped: Bool {
        Self.isDemo || armRule != nil || monitor.instances.contains { $0.id == sourceID && $0.state == .stopped }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(armRule.map { "Pro 自动克隆 · 守候 \($0.gpuName)" } ?? "克隆为另一台 Pro").scaledFont(size: 20, weight: .semibold)
            Text(armRule == nil ? "复制当前系统盘环境与文件，可更换 GPU 型号。每次任务只克隆一台。"
                 : "Pro 资源池出现足够空卡、且源实例已关机时，自动复制系统盘为一台新 Pro。只触发一次（被抢失败最多重试 3 次）。")
                .foregroundStyle(AppTheme.textSecondary)
            if loading && sourceStopped { ProgressView("正在读取 Pro 配置…") }
            if let error { Text(error).foregroundStyle(AppTheme.rose) }
            if let source {
                Text("源实例：\(source.instance.name) · \(source.instance.shortID)")
                Text("数据中心：\(source.instance.dataCenter) · 保持 \(source.instance.gpuCount) 卡")
                Text("系统盘：\(AppFormat.storage(source.systemDiskBytes))，保留源实例容量")
                if let sourceSpec {
                    Text("内存：\(sourceSpec.memoryLabel ?? "—")（源实例规格「\(sourceSpec.name)」），新实例保持相同内存")
                } else if sourceSpecError == nil {
                    ProgressView("正在读取源实例内存…")
                }
                if armRule == nil {
                    Picker("目标 GPU", selection: $gpuName) {
                        ForEach(models) { model in
                            Text("\(model.name) · 空闲 \(model.idle)/\(model.total)").tag(model.name)
                        }
                    }
                } else {
                    let stat = models.first { AutoDLAPI.normalizedGPUName($0.name) == AutoDLAPI.normalizedGPUName(gpuName) }
                    Text("目标 GPU：\(gpuName)" + (stat.map { " · 当前空闲 \($0.idle)/\($0.total)" } ?? ""))
                }
                if loadingSpecs { ProgressView("正在读取 CPU / 内存规格…") }
                if let specError { Text(specError).foregroundStyle(AppTheme.rose) }
                if !sameMemorySpecs.isEmpty {
                    Picker("配置规格", selection: $specID) {
                        ForEach(sameMemorySpecs) { spec in
                            Text(spec.resources.isEmpty ? spec.name : "\(spec.name) · \(spec.resources)").tag(spec.id)
                        }
                    }
                }
                if let spec = selectedSpec, let price = spec.hourlyPrice {
                    Text(String(format: "标价约 ¥%.2f/卡·时，%d 卡约 ¥%.2f/时；系统盘另按日计费，折扣与实际费用以下单时为准。",
                                price, source.instance.gpuCount, price * Double(source.instance.gpuCount)))
                        .foregroundStyle(AppTheme.amber)
                } else if selectedSpec != nil {
                    Text("当前规格价格暂不可用，请刷新或换一个规格后再确认。")
                        .foregroundStyle(AppTheme.amber)
                }
                Text("空闲数是数据中心合计，实际调度还需满足卡数、CUDA 和规格。结果未知时停止重试，请先核对订单。")
                    .foregroundStyle(AppTheme.textTertiary)
            }
            if let memoryBlock { Text(memoryBlock).foregroundStyle(AppTheme.rose) }
            if let reason = blockReason { Text(reason).foregroundStyle(AppTheme.amber) }
            HStack {
                Button("刷新配置") { reloads += 1 }
                Spacer()
                Button("取消") { dismiss() }
                Button(armRule == nil ? "克隆一台…" : "开启自动克隆…") { confirming = true }
                    .buttonStyle(ActionButtonStyle(tint: AppTheme.amber, prominent: true))
                    .disabled(loading || loadingSpecs || error != nil || specError != nil || selectedSpec?.hourlyPrice == nil || source == nil || blockReason != nil
                              || memoryBlock != nil || sourceSpec == nil || !(selectedSpec.map { s in sourceSpec?.sameMemory(as: s) == true } ?? false))
            }
        }
        .scaledFont(size: 12)
        .foregroundStyle(AppTheme.textPrimary)
        .padding(24)
        .frame(width: 640)
        .background(AppTheme.pageBackground)
        .task(id: "\(reloads)|\(sourceStopped)") { await load() }
        .task(id: "\(gpuName)|\(reloads)|\(sourceSpec?.id ?? 0)") { await loadSpecs() }
        .alert(armRule == nil ? "确认克隆并创建计费 Pro 实例？" : "开启 Pro 自动克隆？", isPresented: $confirming) {
            Button(armRule == nil ? "确认克隆一台" : "确认开启") {
                if Self.isDemo { dismiss(); return }
                guard let source, let spec = selectedSpec else { return }
                if let armRule {
                    market.setProAutoClone(id: armRule.id, sourceID: source.instance.id, specID: spec.id, specName: spec.name,
                                           systemDiskBytes: source.systemDiskBytes, minCards: source.instance.gpuCount)
                    dismiss()
                } else if monitor.startProClone(source: source, gpuName: gpuName, spec: spec) { dismiss() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text((armRule == nil ? "" : "出现空卡且源实例已关机时自动下单：")
                 + "将「\(source?.instance.name ?? "")」复制为 \(gpuName) · \(selectedSpec?.name ?? "") ×\(source?.instance.gpuCount ?? 1) 的新 Pro 实例，内存 \(selectedSpec?.memoryLabel ?? "—") 与源实例相同，保留系统盘容量。新实例按量计费，系统盘另按日计费；源实例继续保留并可能继续产生存储费用。")
        }
    }

    private func load() async {
        loading = true
        error = nil
        source = nil
        models = []
        gpuName = ""
        specs = []
        specID = 0
        sourceSpec = nil
        sourceSpecError = nil
        guard sourceStopped else { loading = false; return }
        do {
            let result: (AutoDLAPI.ProCloneSource, [GPUTypeStat])
            if Self.isDemo, let instance = monitor.instances.first(where: { $0.id == sourceID }) {
                result = (AutoDLAPI.ProCloneSource(instance: instance, systemDiskBytes: 30 * 1_073_741_824,
                                                  machineCUDA: 120, baseImageUUID: "demo-image", cgApplicationInfo: [:]),
                          [GPUTypeStat(name: instance.gpuName, idle: 4, total: 40), GPUTypeStat(name: "vGPU-48GB", idle: 2, total: 100)])
            } else {
                result = try await monitor.fetchProCloneOptions(sourceID: sourceID)
            }
            guard !Task.isCancelled else { return }
            source = result.0
            models = result.1.filter { !$0.isCPUOnly }
            if Self.isDemo {
                sourceSpec = AutoDLAPI.ProGPUSpec(id: 1, name: "基础规格", hourlyPrice: 3.03, resources: "4～8 核 / 20～40 GB",
                                                  memoryFrom: 20 * 1_073_741_824, memoryTo: 40 * 1_073_741_824)
            } else {
                do { sourceSpec = try await monitor.fetchProSourceSpec(source: result.0) } catch {
                    guard !Task.isCancelled else { return }
                    sourceSpecError = error.localizedDescription
                }
            }
            if let armRule {
                gpuName = models.first { AutoDLAPI.normalizedGPUName($0.name) == AutoDLAPI.normalizedGPUName(armRule.gpuName) }?.name
                    ?? armRule.gpuName
            } else {
                gpuName = models.first { AutoDLAPI.normalizedGPUName($0.name) == AutoDLAPI.normalizedGPUName(result.0.instance.gpuName) }?.name
                    ?? models.first?.name ?? ""
                if models.isEmpty { error = "这个数据中心暂无可选择的 Pro GPU 型号" }
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func loadSpecs() async {
        guard !gpuName.isEmpty else { return }
        loadingSpecs = true
        specError = nil
        specs = []
        specID = 0
        do {
            let result = Self.isDemo
                ? [AutoDLAPI.ProGPUSpec(id: 1, name: "基础规格", hourlyPrice: 3.03, resources: "4～8 核 / 20～40 GB",
                                        memoryFrom: 20 * 1_073_741_824, memoryTo: 40 * 1_073_741_824)]
                : try await monitor.fetchProCloneSpecs(gpuName: gpuName)
            guard !Task.isCancelled else { return }
            specs = result
            // Same model: the source's own spec; otherwise the first with the source's memory.
            let usable = sourceSpec.map { source in result.filter { $0.sameMemory(as: source) } } ?? []
            specID = (usable.first { $0.id == sourceSpec?.id } ?? usable.first)?.id ?? 0
            if result.isEmpty { specError = "该型号暂无按量计费规格，请换一个型号" }
        } catch {
            guard !Task.isCancelled else { return }
            specError = error.localizedDescription
        }
        loadingSpecs = false
    }
}
