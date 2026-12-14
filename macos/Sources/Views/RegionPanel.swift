import SwiftUI

/// What the user can do in one region: their instances there (can the home machine start? can it be cloned?)
/// and every model that currently has idle cards.
struct RegionPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var market: MarketStore
    let regionSign: String
    let regionName: String

    @State private var expandedModels: Set<String> = []
    @State private var customModel = ""
    @State private var cloneConfirmRule: RegionAlertRule?
    @State private var cloneConfirmSource: AutoDLInstance?
    @State private var reviewedCloneOrder: PendingCloneOrder?
    @State private var reviewedOrderMonitorID: String?
    @State private var createSheetRule: RegionAlertRule?
    @State private var newCloneTaskSource: AutoDLInstance?

    @State private var proCloneSource: AutoDLInstance?
    /// Arming a Pro rule's auto-clone: the source and the rule it waits on.
    private struct ProArm: Identifiable { let source: AutoDLInstance; let rule: RegionAlertRule; var id: String { rule.id } }
    @State private var proArm: ProArm?
    @State private var proSourceID: String?
    @State private var proModels: [GPUTypeStat] = []
    @State private var proModelsError: String?

    /// Ordinary machines use host-based cloning; Pro has a separate clone entry below.
    private var mine: [AutoDLInstance] {
        model.instances.filter { !$0.isPro && market.canonicalSign(for: $0.regionSign) == regionSign }
    }

    private var proMine: [AutoDLInstance] {
        model.instances.filter { $0.isPro && market.regionSign(for: $0) == regionSign }
    }

    private var snapshot: RegionSnapshot? { market.regionSnapshots[regionSign] }

    /// The instance the cards are judged against: the monitor target if it lives here, otherwise the first one.
    private var focus: AutoDLInstance? {
        mine.first { $0.id == model.selectedInstanceID } ?? mine.first
    }

    private var requiredCards: Int { focus?.gpuCount ?? 1 }

    private var cloneSource: AutoDLInstance? {
        guard let accountID = model.current?.id,
              let id = market.cloneSourceID(accountID: accountID, regionSign: regionSign) else { return nil }
        return mine.first { $0.id == id }
    }

    private var myModels: Set<String> { Set(mine.map(\.gpuName)) }
    private var myMachines: Set<String> { Set(mine.map { $0.machineID.lowercased() }) }

    var body: some View {
        VStack(spacing: 14) {
            instancesSection
            proInstancesSection
            cloneOrdersSection
            rulesSection
            modelsSection
        }
        .task(id: "\(model.current?.id ?? "")|\(regionSign)|\(mine.map(\.id).joined(separator: ","))") {
            guard let accountID = model.current?.id,
                  market.cloneSourceID(accountID: accountID, regionSign: regionSign) == nil else { return }
            let existingSourceID = rules.first(where: { $0.autoClone })?.cloneSourceID
            if let source = mine.first(where: { $0.id == existingSourceID }) ?? focus {
                market.setCloneSource(accountID: accountID, regionSign: regionSign, sourceID: source.id)
            }
        }
        .alert("开始新克隆任务？",
               isPresented: Binding(get: { newCloneTaskSource != nil }, set: { if !$0 { newCloneTaskSource = nil } }),
               presenting: newCloneTaskSource) { source in
            Button("开始新任务") { model.beginCloneTask(sourceID: source.id) }
            Button("取消", role: .cancel) {}
        } message: { source in
            Text("将允许从「\(source.name)」再克隆一台新的计费实例。新任务开始后需重新选择候选显卡；有未核对订单时不能开始。")
        }
        .alert(
            "开启自动克隆？",
            isPresented: Binding(get: { cloneConfirmRule != nil }, set: { if !$0 { cloneConfirmRule = nil } }),
            presenting: cloneConfirmRule
        ) { rule in
            Button("开启（仅一次）") {
                if let source = cloneConfirmSource {
                    model.enableAutoClone(ruleID: rule.id, sourceID: source.id)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { rule in
            Text("\(rule.gpuName) 在 \(rule.regionName) 有 ≥\(rule.minCards) 卡的空闲机器时（包括现在已有的），会自动把「\(cloneConfirmSource?.name ?? "—")」按量计费克隆过去（系统盘 + 数据盘 + 稀疏文件优化），新实例开始计费。同一源实例的所有候选显卡只抢一台，任一种触发后其他候选停止；继续添加型号也不会再下单，需要明确开始新任务。源实例正在使用 GPU 时不会克隆。每轮结束后约等 1 秒；失败时退避。库存不足时总共最多尝试 3 次；结果未知时停止等待核对。")
        }
        .alert(
            "确认已核对克隆订单？",
            isPresented: Binding(get: { reviewedCloneOrder != nil }, set: { if !$0 { reviewedCloneOrder = nil } }),
            presenting: reviewedCloneOrder
        ) { order in
            Button("已核对，解除保护") {
                model.monitors.first { $0.id == reviewedOrderMonitorID }?
                    .acknowledgeCloneOrder(sourceID: order.sourceID, orderID: order.id)
            }
            Button("取消", role: .cancel) {}
        } message: { order in
            Text("请先在 AutoDL 控制台确认之前请求是否创建了实例、是否正在计费。解除保护后，克隆需明确开始新任务，创建需重新开启规则；不会关闭或删除任何已有实例。")
        }
        .sheet(item: $createSheetRule) { rule in
            AutoCreateSheet(
                rule: rule,
                cheapest: snapshot?.models.first { $0.gpuName == rule.gpuName }?.cheapest,
                initialAccountID: (model.current?.authFailure == nil ? model.current?.id : nil)
                    ?? model.monitors.first { $0.authFailure == nil }?.id ?? ""
            )
            .environmentObject(model)
        }
        .sheet(item: $proCloneSource) { source in
            if let monitor = model.monitors.first(where: { $0.instances.contains { $0.id == source.id } }) {
                ProCloneSheet(monitor: monitor, market: market, sourceID: source.id)
            }
        }
        .sheet(item: $proArm) { arm in
            if let monitor = model.monitors.first(where: { $0.instances.contains { $0.id == arm.source.id } }) {
                ProCloneSheet(monitor: monitor, market: market, sourceID: arm.source.id, armRule: arm.rule)
            }
        }
    }

    @ViewBuilder
    private var cloneOrdersSection: some View {
        if let monitor = model.current, let sourceID = monitor.preparingCloneSourceID, (mine + proMine).contains(where: { $0.id == sourceID }) {
            HStack {
                Text("正在准备克隆，尚未发送订单")
                Spacer()
                Button("取消克隆") { monitor.cancelPreparingClone(sourceID: sourceID) }
            }
            .scaledFont(size: 12)
        }
        // Create orders belong to whichever account was chosen for them, not necessarily the one on screen.
        ForEach(model.monitors) { monitor in
            ForEach(monitor.pendingCloneOrders.values.filter {
                market.canonicalSign(for: $0.regionSign) == regionSign && ($0.isCreate || monitor.id == model.current?.id)
            }.sorted { $0.id < $1.id }) { order in
                HStack {
                    Text("\(order.kindLabel)订单待核对 · \(order.sourceName)\(model.hasMultipleAccounts ? " · \(monitor.account.name)" : "")")
                        .foregroundStyle(AppTheme.amber)
                    Spacer()
                    Link("打开控制台", destination: URL(string: order.proSystemDiskBytes == nil
                         ? "https://www.autodl.com/console/instance/list"
                         : "https://www.autodl.com/console/instance/pro/list")!)
                    Button("已核对…") {
                        reviewedOrderMonitorID = monitor.id
                        reviewedCloneOrder = order
                    }
                    .disabled(monitor.cloneInFlight)
                }
                .scaledFont(size: 12)
            }
        }
    }

    // MARK: My instances in this region

    private var instancesSection: some View {
        TermSection("本区我的普通实例") {
            Text(mine.isEmpty ? "无" : "\(mine.count) 台")
                .scaledFont(size: 11, weight: .semibold)
                .foregroundStyle(AppTheme.textTertiary)
        } content: {
            if mine.isEmpty {
                Text("你在这个区没有普通实例。可以给想要的型号加通知规则，再点规则上的「创建」，有空卡时用你的镜像自动新建一台。")
                    .scaledFont(size: 12)
                    .foregroundStyle(AppTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(mine.enumerated()), id: \.element.id) { index, instance in
                        if index > 0 {
                            Rectangle().fill(AppTheme.border.opacity(0.6)).frame(height: 1)
                        }
                        RegionInstanceRow(
                            instance: instance,
                            isTarget: instance.id == model.selectedInstanceID,
                            verdict: verdict(for: instance),
                            home: snapshot?.machine(withID: instance.machineID),
                            ownIdle: ownMachineIdle(for: instance),
                            targetTotal: instance.id == model.selectedInstanceID ? model.stock?.totalGPUs : nil,
                            onSelect: { model.selectInstance(instance.id) }
                        )
                    }
                }
                .padding(.vertical, -4)
            }
        }
    }

    /// Idle cards on the instance's own machine that it can actually start on. The instance already owns its
    /// instance slot, so a full slot count does not matter, but the machine has to be online.
    private func ownMachineIdle(for instance: AutoDLInstance) -> Int {
        if let snapshot {
            guard let home = snapshot.machine(withID: instance.machineID) else { return 0 }
            return home.isOnline ? home.gpuIdle : 0
        }
        return instance.homeIdle ?? 0
    }

    struct Verdict {
        let label: String
        let tint: Color
    }

    /// Answers "can I get a card in this region?" for one instance, from the home machine outwards.
    private func verdict(for instance: AutoDLInstance) -> Verdict {
        switch instance.state {
        case .running where !instance.isNoCardMode:
            return Verdict(label: "运行中 · 占用 GPU", tint: AppTheme.mint)
        case .running:
            // No-card mode holds no GPU, so judge whether a GPU start would work, like a stopped instance.
            guard snapshot != nil else { return Verdict(label: "无卡运行 · 未占用 GPU", tint: AppTheme.aqua) }
            let idle = ownMachineIdle(for: instance)
            if idle >= instance.gpuCount {
                return Verdict(label: "无卡运行 · 本机有 \(idle) 张空卡，关机后可用 GPU 开机", tint: AppTheme.aqua)
            }
            return Verdict(label: "无卡运行 · 本机暂无空卡", tint: AppTheme.aqua)
        case .starting, .stopping: return Verdict(label: instance.state.label, tint: AppTheme.amber)
        case .unknown: return Verdict(label: "状态未知", tint: AppTheme.violet)
        case .stopped: break
        }
        guard let snapshot else {
            return Verdict(label: market.regionErrors[regionSign] == nil ? "扫描中…" : "扫描失败", tint: AppTheme.textTertiary)
        }

        let homeIdle = ownMachineIdle(for: instance)
        if homeIdle >= instance.gpuCount {
            return Verdict(label: "本机有 \(homeIdle) 张空卡 · 可直接开机", tint: AppTheme.mint)
        }

        let sameModel = snapshot.rentableMachines.filter {
            $0.gpuName == instance.gpuName
                && $0.id.lowercased() != instance.machineID.lowercased()
                && $0.gpuIdle >= instance.gpuCount
        }
        if !sameModel.isEmpty {
            return Verdict(label: "本机已满 · 本区另有 \(sameModel.count) 台 \(instance.gpuName) 可克隆", tint: AppTheme.aqua)
        }
        if snapshot.models.contains(where: { $0.bestSingleMachine >= instance.gpuCount }) {
            return Verdict(label: "本区没有空的 \(instance.gpuName) · 可换型号克隆", tint: AppTheme.amber)
        }
        return Verdict(label: "本区暂无可用空卡", tint: AppTheme.rose)
    }

    // MARK: Alert rules

    private var rules: [RegionAlertRule] { market.rules(in: regionSign).filter { !$0.pro } }
    private var proRules: [RegionAlertRule] { market.rules(in: regionSign).filter(\.pro) }
    /// The Pro an armed Pro rule would clone: the chosen one, else one already armed, else a stopped one.
    private var proSource: AutoDLInstance? {
        proMine.first { $0.id == proSourceID }
            ?? proMine.first { source in proRules.contains { $0.autoClone && $0.cloneSourceID == source.id } }
            ?? proMine.first { $0.state == .stopped } ?? proMine.first
    }

    private func addRule(_ gpuName: String) {
        market.addRule(regionSign: regionSign, regionName: regionName, gpuName: gpuName, minCards: requiredCards)
        model.requestNotificationAccessIfNeeded()
    }

    private var addableModels: [(name: String, detail: String)] {
        let taken = Set(rules.map(\.gpuName))
        return (market.gpuTypesByRegion[regionSign] ?? [])
            .filter { !$0.isCPUOnly && !taken.contains($0.name) }
            .map { ($0.name, "空闲 \($0.idle) / 共 \($0.total)") }
    }

    private var modelListStatus: String {
        if market.loadingGPUTypes.contains(regionSign) { return "正在加载本区型号…" }
        if market.gpuTypeErrors[regionSign] != nil { return "本区型号加载失败，旧列表可能过期；可刷新重试或手输" }
        guard let types = market.gpuTypesByRegion[regionSign] else { return "等待加载本区型号，也可以手输" }
        return types.contains(where: { !$0.isCPUOnly })
            ? "下拉为本区普通资源池型号，零空卡型号也可先加通知"
            : "本区没有可添加的 GPU 型号"
    }

    @ViewBuilder
    private var proInstancesSection: some View {
        if !proMine.isEmpty || market.supportsPro(regionSign: regionSign) {
            TermSection(proMine.isEmpty ? "Pro 资源池 · 自动抢卡" : "本区我的 Pro 实例 · 独立资源池") {
                Text(proMine.isEmpty ? "数据中心 \(proCenter ?? "—")" : "\(proMine.count) 台").scaledFont(size: 11)
            } content: {
                VStack(alignment: .leading, spacing: 10) {
                    Text(proMine.isEmpty
                         ? "Pro 库存按数据中心查询，与下方普通资源池独立。添加想要的型号，点“创建”后出现空卡就自动新建一台 Pro（按量计费）。"
                         : "Pro 库存按数据中心查询，与下方普通资源池独立。换 GPU 克隆请点右侧“克隆 Pro…”，选择实例可在顶部查看库存。")
                        .foregroundStyle(AppTheme.textTertiary)
                    ForEach(proMine) { instance in
                        HStack(spacing: 12) {
                            Button {
                                model.selectInstance(instance.id)
                            } label: {
                                Text("\(instance.id == model.selectedInstanceID ? "◎ " : "")\(instance.name) · \(instance.gpuName) ×\(instance.gpuCount) · \(instance.statusLabel)")
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if instance.id == model.selectedInstanceID, let stock = model.stock {
                                Text("数据中心空闲 \(stock.idleGPUs) 张 · 是否可开机以调度结果为准")
                            }
                            if market.consumedCloneSources.contains(instance.id) {
                                Button("新克隆任务…") { newCloneTaskSource = instance }
                            }
                            Button("克隆 Pro…") { proCloneSource = instance }
                                .disabled(instance.state != .stopped || model.isBusy(instance.id)
                                          || market.consumedCloneSources.contains(instance.id))
                                .help("复制系统盘到另一台 Pro，可选择其他 GPU 型号；请先关机")
                            InstancePowerButton(instance: instance)
                        }
                    }
                    if !proMine.isEmpty { Divider().overlay(AppTheme.border) }
                    proRulesArea
                }
                .scaledFont(size: 11)
            }
            .task(id: "\(model.current?.id ?? "")|\(proCenter ?? "")") { await loadProModels() }
        }
    }

    /// The region's Pro data center: from the catalog, else from a Pro instance that lives here.
    private var proCenter: String? {
        market.dataCenter(for: regionSign) ?? proMine.first.map(\.dataCenter).flatMap { $0.isEmpty ? nil : $0 }
    }

    private func loadProModels() async {
        guard let center = proCenter,
              let monitor = model.monitors.first(where: { $0.instances.contains { $0.isPro && $0.dataCenter == center } })
                ?? (model.current?.authFailure == nil ? model.current : nil)
                ?? model.monitors.first(where: { $0.authFailure == nil })
        else { return }
        do {
            let models = try await monitor.fetchProModels(dataCenter: center)
            guard !Task.isCancelled else { return }
            proModels = models.filter { !$0.isCPUOnly }.sorted { ($0.idle, $1.name) > ($1.idle, $0.name) }
            proModelsError = nil
        } catch {
            guard !Task.isCancelled else { return }
            proModelsError = error.localizedDescription
        }
    }

    /// Pro counterpart of the ordinary rules: watch the data center's Pro pool for a model and, once armed,
    /// clone a stopped Pro onto it the first time enough cards show up.
    @ViewBuilder
    private var proRulesArea: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(proMine.isEmpty ? "Pro 资源池通知 / 自动创建" : "Pro 资源池通知 / 自动克隆 / 自动创建")
                    .scaledFont(size: 11.5, weight: .semibold)
                if proRules.isEmpty {
                    Text("未设置").foregroundStyle(AppTheme.textTertiary)
                } else if proRules.contains(where: \.autoOrder) {
                    Text("已开启自动\(proRules.contains(where: \.autoCreate) ? "创建" : "克隆") · 每轮后约等 1 秒")
                        .foregroundStyle(AppTheme.textTertiary)
                }
                Spacer(minLength: 0)
                if !proMine.isEmpty { proSourceMenu }
            }
            if proRules.isEmpty {
                Text("选想要的 Pro 型号：本数据中心 Pro 池出现空卡时通知你；点“创建”会在出现空卡时自动新建一台 Pro"
                     + (proMine.isEmpty ? "" : "，点“克隆”会在源实例已关机时自动克隆一台") + "（都只触发一次）。")
                    .foregroundStyle(AppTheme.textTertiary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                    ForEach(proRules) { rule in proRuleChip(rule) }
                }
            }
            HStack(spacing: 8) {
                Menu {
                    ForEach(proModels.filter { stat in !proRules.contains { $0.gpuName == stat.name } }) { stat in
                        Button("\(stat.name)    空闲 \(stat.idle)/\(stat.total)") {
                            market.addProRule(regionSign: regionSign, regionName: regionName, gpuName: stat.name,
                                              minCards: proSource?.gpuCount ?? 1)
                        }
                    }
                } label: {
                    Text("+ 添加 Pro 型号")
                        .scaledFont(size: 11, weight: .medium)
                        .foregroundStyle(AppTheme.textSecondary)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(AppTheme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(proModels.isEmpty)
                Button("刷新型号") { Task { await loadProModels() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.textTertiary)
                if let proModelsError {
                    Text("Pro 型号读取失败：\(proModelsError)").foregroundStyle(AppTheme.amber)
                }
            }
        }
    }

    /// Which stopped Pro an armed clone copies.
    private var proSourceMenu: some View {
        HStack(spacing: 6) {
            Text("克隆源")
            Menu {
                ForEach(proMine) { source in
                    Button("\(source.name) · \(source.gpuName) ×\(source.gpuCount) · \(source.statusLabel)") {
                        guard proSource?.id != source.id else { return }
                        // Switching the source withdraws clones armed for the old one in this region.
                        for rule in proRules where rule.autoClone {
                            market.setAutoClone(id: rule.id, enabled: false, sourceID: nil)
                        }
                        proSourceID = source.id
                    }
                }
            } label: {
                Text(proSource.map { "\($0.name) · \($0.shortID)" } ?? "请选择")
            }
            .fixedSize()
        }
    }

    private func proRuleChip(_ rule: RegionAlertRule) -> some View {
        let hits = market.matches(for: rule)
        let scanFailure = market.ruleScanStatus[rule.id]?.lastError
        let live = !hits.isEmpty && scanFailure == nil
        let armedSource = proMine.first { $0.id == rule.cloneSourceID }
        let consumed = proSource.map { market.consumedCloneSources.contains($0.id) } ?? true
        return HStack(spacing: 8) {
            Text(live ? "●" : "○")
                .scaledFont(size: 10)
                .foregroundStyle(live ? AppTheme.mint : AppTheme.textTertiary)
            Text(rule.gpuName)
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                let steps = [1, 2, 4, 8]
                market.setMinCards(id: rule.id, steps.first { $0 > rule.minCards } ?? 1)
            } label: {
                Text("≥\(rule.minCards) 卡")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(AppTheme.aqua)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(AppTheme.aqua.opacity(0.4), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .help("数据中心 Pro 池合计至少 \(rule.minCards) 张空闲才触发，点击切换 1 / 2 / 4 / 8；克隆时还会不少于源实例卡数")
            Button {
                if rule.autoCreate {
                    market.setAutoCreate(id: rule.id, enabled: false)
                } else {
                    createSheetRule = rule
                }
            } label: {
                Text(rule.autoCreate ? "创建 开" : "创建")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(rule.autoCreate ? AppTheme.amber : AppTheme.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder((rule.autoCreate ? AppTheme.amber : AppTheme.textTertiary).opacity(0.5), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .help(rule.autoCreate
                  ? "已开启：Pro 池出现 ≥\(rule.minCards) 张空闲 \(rule.gpuName) 时，用「\(rule.createImageName ?? "镜像")」新建一台 \(rule.proSpecName ?? "") Pro，只触发一次。点击关闭"
                  : "出现空卡时自动新建一台这个型号的 Pro（按量计费，选镜像、规格、卡数）")
            if !proMine.isEmpty {
                Button {
                    if rule.autoClone {
                        market.setAutoClone(id: rule.id, enabled: false, sourceID: nil)
                    } else if let proSource {
                        proArm = ProArm(source: proSource, rule: rule)
                    }
                } label: {
                    Text(rule.autoClone ? "克隆 开" : "克隆")
                        .scaledFont(size: 11, weight: .semibold)
                        .foregroundStyle(rule.autoClone ? AppTheme.amber : AppTheme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder((rule.autoClone ? AppTheme.amber : AppTheme.textTertiary).opacity(0.5), lineWidth: 1)
                        }
                }
                .buttonStyle(.plain)
                .disabled(!rule.autoClone && consumed)
                .help(rule.autoClone
                      ? "已开启：出现空卡且「\(armedSource?.name ?? "源实例")」已关机时，自动克隆为 \(rule.gpuName) · \(rule.proSpecName ?? "")，只触发一次。点击关闭"
                      : (consumed ? "该源实例本次克隆任务已触发，请先点“新克隆任务…”" : "出现空卡时自动把源实例克隆为这个型号的新 Pro（按量计费，保留系统盘）"))
            }
            Text(scanFailure != nil
                 ? (hits.isEmpty ? "扫描失败" : "数据过期")
                 : (live ? "空闲 \(hits.reduce(0) { $0 + $1.gpuIdle }) 张" : "暂无"))
                .scaledFont(size: 10.5)
                .foregroundStyle(scanFailure != nil ? AppTheme.amber : (live ? AppTheme.mint : AppTheme.textTertiary))
                .help(scanFailure.map { "最近一次扫描失败：\($0)" } ?? "数据中心合计，实际调度还需满足卡数、CUDA 和规格")
            Button {
                market.removeRule(id: rule.id)
            } label: {
                Text("×").scaledFont(size: 13, weight: .bold).foregroundStyle(AppTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("删除这条规则")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(live ? AppTheme.mint.opacity(0.4) : AppTheme.border, lineWidth: 1)
        }
    }

    private var rulesSection: some View {
        TermSection("普通资源池通知 · \(regionName)") {
            Text(rules.isEmpty ? "未设置" : "\(rules.count) 条规则\(rules.contains(where: \.autoOrder) ? " · 每轮后约等 1 秒" : "")")
                .scaledFont(size: 11)
                .foregroundStyle(AppTheme.textTertiary)
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                cloneTaskControls
                if rules.isEmpty {
                    Text("选一个或几个型号，它们在本区出现空卡时通知你（单机至少 N 张，一次出现只提醒一次）。")
                        .scaledFont(size: 12)
                        .foregroundStyle(AppTheme.textTertiary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(rules) { rule in
                            ruleChip(rule)
                        }
                    }
                }

                HStack(spacing: 8) {
                    Menu {
                        ForEach(addableModels, id: \.name) { item in
                            Button(item.detail.isEmpty ? item.name : "\(item.name)    \(item.detail)") { addRule(item.name) }
                        }
                    } label: {
                        Text("+ 添加型号")
                            .scaledFont(size: 11, weight: .medium)
                            .foregroundStyle(AppTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .overlay {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(AppTheme.border, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()

                    TextField("输入型号名回车添加", text: $customModel)
                        .textFieldStyle(.plain)
                        .scaledFont(size: 11)
                        .foregroundStyle(AppTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(width: 176, height: 26)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(AppTheme.border, lineWidth: 1)
                        }
                        .onSubmit {
                            addRule(customModel)
                            customModel = ""
                        }
                        .help("型号名需与 AutoDL 一致，例如 RTX 4090、vGPU-48GB。写错只会一直没有提醒。")

                    Text(modelListStatus)
                        .scaledFont(size: 10.5)
                        .foregroundStyle(AppTheme.textTertiary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var cloneTaskControls: some View {
        if !mine.isEmpty {
            HStack(spacing: 10) {
                Text("克隆源")
                Menu {
                    ForEach(mine) { source in
                        Button("\(source.name) · \(source.gpuName) · \(source.shortID)") {
                            guard let accountID = model.current?.id, cloneSource?.id != source.id else { return }
                            // Changing the source explicitly withdraws the old candidates in this region.
                            for rule in rules where rule.autoClone {
                                market.setAutoClone(id: rule.id, enabled: false, sourceID: nil)
                            }
                            market.setCloneSource(accountID: accountID, regionSign: regionSign, sourceID: source.id)
                        }
                    }
                } label: {
                    Text(cloneSource.map { "\($0.name) · \($0.gpuName) · \($0.shortID)" } ?? "请选择源实例")
                }
                if let source = cloneSource, market.consumedCloneSources.contains(source.id) {
                    Text(rules.contains(where: { $0.autoClone && $0.cloneSourceID == source.id })
                         ? "本次任务重试中 · 仍只克隆一台" : "本次任务已触发 · 其他候选已停止")
                        .foregroundStyle(AppTheme.amber)
                    Button("开始新克隆任务…") { newCloneTaskSource = source }
                } else {
                    Text("多个型号互为候选，只克隆一台").foregroundStyle(AppTheme.textTertiary)
                }
                Spacer(minLength: 0)
            }
            .scaledFont(size: 11)
        }
    }

    private func ruleChip(_ rule: RegionAlertRule) -> some View {
        let hits = market.matches(for: rule)
        let scanFailure = market.ruleScanStatus[rule.id]?.lastError
        let live = !hits.isEmpty && scanFailure == nil
        return HStack(spacing: 8) {
            Text(live ? "●" : "○")
                .scaledFont(size: 10)
                .foregroundStyle(live ? AppTheme.mint : AppTheme.textTertiary)
            Text(rule.gpuName)
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button {
                let steps = [1, 2, 4, 8]
                let next = steps.first { $0 > rule.minCards } ?? 1
                market.setMinCards(id: rule.id, next)
            } label: {
                Text("≥\(rule.minCards) 卡")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(AppTheme.aqua)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(AppTheme.aqua.opacity(0.4), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .help("单机至少 \(rule.minCards) 张空闲才提醒，点击切换 1 / 2 / 4 / 8")
            Button {
                if rule.autoClone {
                    market.setAutoClone(id: rule.id, enabled: false, sourceID: nil)
                } else if let cloneSource {
                    cloneConfirmSource = cloneSource
                    cloneConfirmRule = rule
                }
            } label: {
                Text(rule.autoClone ? "克隆 开" : "克隆")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(rule.autoClone ? AppTheme.amber : AppTheme.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder((rule.autoClone ? AppTheme.amber : AppTheme.textTertiary).opacity(0.5), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .disabled(!rule.autoClone && (cloneSource == nil || market.consumedCloneSources.contains(cloneSource?.id ?? "")))
            .help(rule.autoClone
                  ? "已开启：出现空卡时自动克隆「\(mine.first { $0.id == rule.cloneSourceID }?.name ?? "源实例")」，只触发一次。点击关闭"
                  : "出现空卡时自动克隆本区实例到这台机器（按量计费，系统盘+数据盘+稀疏优化）")
            Button {
                if rule.autoCreate {
                    market.setAutoCreate(id: rule.id, enabled: false)
                } else {
                    createSheetRule = rule
                }
            } label: {
                Text(rule.autoCreate ? "创建 开" : "创建")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(rule.autoCreate ? AppTheme.amber : AppTheme.textTertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder((rule.autoCreate ? AppTheme.amber : AppTheme.textTertiary).opacity(0.5), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .help(rule.autoCreate
                  ? "已开启：出现空卡时用镜像「\(rule.createImageName ?? "—")」新建 \(rule.minCards) 卡实例，只触发一次。点击关闭"
                  : "出现空卡时用「我的镜像」新建一台实例（按量计费），不需要本区已有实例")
            Text(scanFailure != nil
                 ? (hits.isEmpty ? "扫描失败" : "数据过期 · 上次 \(hits.count) 台")
                 : (live ? "现有 \(hits.count) 台" : "暂无"))
                .scaledFont(size: 10.5)
                .foregroundStyle(scanFailure != nil ? AppTheme.amber : (live ? AppTheme.mint : AppTheme.textTertiary))
                .help(scanFailure.map { "最近一次扫描失败：\($0)。显示的是上一次成功的结果，不再是实时数据。" } ?? "")
            Button {
                market.removeRule(id: rule.id)
            } label: {
                Text("×")
                    .scaledFont(size: 13, weight: .bold)
                    .foregroundStyle(AppTheme.textTertiary)
            }
            .buttonStyle(.plain)
            .help("删除这条规则")
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(live ? AppTheme.mint.opacity(0.4) : AppTheme.border, lineWidth: 1)
        }
    }

    // MARK: Models with idle cards

    private var modelsSection: some View {
        TermSection("本区空闲显卡 · 普通资源池 · \(regionName)") {
            if market.loadingRegions.contains(regionSign) {
                Text("扫描中…")
                    .scaledFont(size: 11, weight: .semibold)
                    .foregroundStyle(AppTheme.amber)
            } else if let snapshot {
                let pools = market.groupSigns(for: regionSign).count
                Text("\(pools > 1 ? "含 \(pools) 个池 · " : "")\(snapshot.idleGPUs) 张 · \(snapshot.idleMachines.count) 台可租 · 更新于 \(AppFormat.time.string(from: snapshot.fetchedAt))")
                    .scaledFont(size: 11)
                    .foregroundStyle(AppTheme.textTertiary)
            }
        } content: {
            if let error = market.regionErrors[regionSign] {
                Text("\(snapshot == nil ? "扫描失败" : "库存已过期，以下为上次成功结果")：\(error)")
                    .scaledFont(size: 11)
                    .foregroundStyle(AppTheme.rose)
            }
            if let snapshot {
                let models = snapshot.displayModels(catalog: market.gpuTypesByRegion[regionSign] ?? [], preferred: myModels)
                if models.isEmpty {
                    Text(market.regionErrors[regionSign] == nil ? "这个区现在没有可租的空闲显卡。" : "上次成功扫描时没有可租的空闲显卡。")
                        .scaledFont(size: 12)
                        .foregroundStyle(AppTheme.textTertiary)
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                } else {
                    modelTable(models)
                }
            } else if market.regionErrors[regionSign] == nil {
                Text("正在扫描这个区的空闲显卡…")
                    .scaledFont(size: 12)
                    .foregroundStyle(AppTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
        }
    }

    private func modelTable(_ models: [ModelSummary]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Color.clear.frame(width: 14)
                columnTitle("型号").frame(width: 170, alignment: .leading)
                columnTitle("空闲卡").frame(width: 56, alignment: .trailing)
                columnTitle("台数").frame(width: 44, alignment: .trailing)
                columnTitle("单机最多").frame(width: 72, alignment: .trailing)
                columnTitle("最低价").frame(width: 76, alignment: .trailing)
                columnTitle("克隆 ≥\(requiredCards) 卡").frame(width: 100, alignment: .leading)
                columnTitle("通知").frame(width: 36, alignment: .center)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 8)

            ForEach(models) { item in
                Rectangle().fill(AppTheme.border.opacity(0.7)).frame(height: 1)
                modelRow(item)
                if !item.machines.isEmpty && expandedModels.contains(item.id) {
                    machineList(item)
                        .padding(.bottom, 10)
                }
            }
        }
    }

    private func columnTitle(_ text: String) -> some View {
        Text(text)
            .scaledFont(size: 11, weight: .semibold)
            .foregroundStyle(AppTheme.textTertiary)
            .lineLimit(1)
    }

    private func modelRow(_ item: ModelSummary) -> some View {
        let mineHere = myModels.contains(item.gpuName)
        let empty = item.machines.isEmpty
        let fits = item.bestSingleMachine >= requiredCards
        let tint = empty ? AppTheme.textTertiary : (fits ? AppTheme.mint : AppTheme.amber)
        return HStack(spacing: 12) {
            Text(empty ? "" : (expandedModels.contains(item.id) ? "▾" : "▸"))
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 14)
            HStack(spacing: 6) {
                if mineHere {
                    Text("◆").foregroundStyle(AppTheme.mint)
                }
                Text(item.gpuName)
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
            }
            .frame(width: 170, alignment: .leading)
            Text("\(item.idleGPUs)")
                .fontWeight(.bold)
                .foregroundStyle(tint)
                .frame(width: 56, alignment: .trailing)
            Text("\(item.machineCount)")
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 44, alignment: .trailing)
            Text("\(item.bestSingleMachine)")
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 72, alignment: .trailing)
            Text(item.cheapest.map { String(format: "¥%.2f/h", $0) } ?? "—")
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 76, alignment: .trailing)
            Text(empty ? "暂无空卡" : (fits ? "✓ 可克隆" : "分散"))
                .fontWeight(.semibold)
                .foregroundStyle(tint)
                .frame(width: 100, alignment: .leading)
                .help(empty ? "本区暂无可租空卡，可点铃铛订阅提醒" :
                    (fits ? "单机最多 \(item.bestSingleMachine) 张空闲，够 \(requiredCards) 卡实例" : "空闲卡分散在多台机器上，单机最多 \(item.bestSingleMachine) 张"))
            bell(for: item.gpuName)
                .frame(width: 36)
            Spacer(minLength: 0)
        }
        .scaledFont(size: 12)
        .monospacedDigit()
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !empty else { return }
            withAnimation(.easeOut(duration: 0.15)) {
                if expandedModels.contains(item.id) { expandedModels.remove(item.id) } else { expandedModels.insert(item.id) }
            }
        }
    }

    private func bell(for gpuName: String) -> some View {
        let existing = market.rule(regionSign: regionSign, gpuName: gpuName)
        return Button {
            if let existing {
                market.removeRule(id: existing.id)
            } else {
                addRule(gpuName)
            }
        } label: {
            Image(systemName: existing == nil ? "bell" : "bell.fill")
                .scaledFont(size: 12, weight: .semibold)
                .foregroundStyle(existing == nil ? AppTheme.textTertiary : AppTheme.amber)
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(existing == nil ? "\(gpuName) 在本区出现空卡时通知我" : "已开启通知（≥\(existing?.minCards ?? 1) 卡），点击关闭")
    }

    private func machineList(_ item: ModelSummary) -> some View {
        let machines = item.machines.sorted { ($0.gpuIdle, $1.id) > ($1.gpuIdle, $0.id) }
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(machines.prefix(14)) { machine in
                let isMine = myMachines.contains(machine.id.lowercased())
                HStack(spacing: 12) {
                    Text(isMine ? "◆" : " ")
                        .foregroundStyle(AppTheme.mint)
                        .frame(width: 14)
                    Text(machine.alias)
                        .foregroundStyle(isMine ? AppTheme.mint : AppTheme.textSecondary)
                        .lineLimit(1)
                        .frame(width: 120, alignment: .leading)
                    AsciiBar(
                        fraction: machine.gpuNumber > 0 ? Double(machine.gpuIdle) / Double(machine.gpuNumber) : 0,
                        cells: max(machine.gpuNumber, 1),
                        tint: machine.gpuIdle >= requiredCards ? AppTheme.mint : AppTheme.amber,
                        size: 11.5
                    )
                    Text("\(machine.gpuIdle)/\(machine.gpuNumber) 空闲")
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(width: 86, alignment: .leading)
                    Text(machine.hourlyPrice.map { String(format: "¥%.2f/h", $0) } ?? "—")
                        .foregroundStyle(AppTheme.textTertiary)
                    if isMine {
                        Text("你的本机")
                            .foregroundStyle(AppTheme.mint)
                    }
                    Spacer(minLength: 0)
                }
                .scaledFont(size: 11.5)
                .monospacedDigit()
            }
            if machines.count > 14 {
                Text("… 还有 \(machines.count - 14) 台")
                    .scaledFont(size: 11)
                    .foregroundStyle(AppTheme.textTertiary)
                    .padding(.leading, 26)
            }
        }
        .padding(.leading, 26)
    }
}

/// Arms a rule's auto-create: which account pays, which image (a PyTorch base image or a saved one), how many
/// cards, how much extra disk.
private struct AutoCreateSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let rule: RegionAlertRule
    /// Cheapest hourly price per card of the model in this region at the last scan.
    let cheapest: Double?

    private enum Source { case base, mine }

    /// Set at creation, not on appear: changing it after the first load starts would cancel that load mid-flight.
    @State private var accountID: String
    @State private var reloads = 0
    @State private var source = Source.base
    @State private var baseImages: [AutoDLAPI.BaseImage] = []
    @State private var privateImages: [AutoDLAPI.PrivateImage] = []
    @State private var loading = false
    @State private var baseError: String?
    @State private var privateError: String?
    @State private var version: String?
    @State private var pythonLabel: String?
    @State private var baseID: String?
    @State private var imageID: String?
    @State private var cards: Int
    @State private var expandGB = 0
    /// Pro only: the GPU spec (CPU / memory tier) the new Pro is scheduled with.
    @State private var specs: [AutoDLAPI.ProGPUSpec] = []
    @State private var specID = 0
    @State private var specError: String?
    @State private var loadingSpecs = false

    init(rule: RegionAlertRule, cheapest: Double?, initialAccountID: String) {
        self.rule = rule
        self.cheapest = cheapest
        _accountID = State(initialValue: initialAccountID)
        _cards = State(initialValue: Self.cardSteps.contains(rule.minCards) ? rule.minCards : 1)
    }

    private static let cardSteps = [1, 2, 4, 8]
    private static let diskSteps = [0, 50, 100, 200, 500]
    private var selectedSpec: AutoDLAPI.ProGPUSpec? { specs.first { $0.id == specID } }
    private var ready: Bool { selected != nil && !accountID.isEmpty && (!rule.pro || selectedSpec != nil) }
    private static let isDemo = ProcessInfo.processInfo.arguments.contains("--demo")

    /// Highest CUDA any scanned machine of this model in the region can run; nil before a scan reported one.
    private var regionCUDA: Double? {
        // Pro hosts are picked by AutoDL inside the data center; the order states the CUDA the image needs.
        if rule.pro { return nil }
        return model.market.regionSnapshots[rule.regionSign]?.machines
            .filter { $0.gpuName == rule.gpuName }
            .compactMap(\.highestCUDA).max()
    }

    private var versions: [String] {
        Array(Set(baseImages.map(\.frameworkVersion))).sorted { Self.newer($0, $1) }
    }
    private var pythons: [String] {
        Array(Set(baseImages.filter { $0.frameworkVersion == version }.map(\.pythonLabel))).sorted { Self.newer($0, $1) }
    }
    private var cudas: [AutoDLAPI.BaseImage] {
        baseImages.filter { $0.frameworkVersion == version && $0.pythonLabel == pythonLabel }
            .sorted { Self.newer($0.cuda, $1.cuda) }
    }

    private var selected: AppModel.CreateImage? {
        switch source {
        case .base:
            return baseImages.first { $0.id == baseID }.map {
                AppModel.CreateImage(uuid: $0.id, name: $0.displayName, isBase: true, cuda: $0.cuda)
            }
        case .mine:
            return privateImages.first { $0.id == imageID }.map {
                AppModel.CreateImage(uuid: $0.id, name: $0.name, isBase: false, cuda: $0.cuda)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.pro ? "自动创建新 Pro 实例" : "自动创建新实例")
                    .scaledFont(size: 15, weight: .bold)
                    .foregroundStyle(AppTheme.textPrimary)
                Text("\(rule.regionName)\(rule.pro ? " · Pro 资源池" : "") · \(rule.gpuName)")
                    .scaledFont(size: 11)
                    .foregroundStyle(AppTheme.textTertiary)
            }

            if model.monitors.count > 1 {
                field("下单账户") {
                    HStack(spacing: 6) {
                        ForEach(model.monitors) { monitor in
                            choice(monitor.account.name, selected: accountID == monitor.id) { accountID = monitor.id }
                                .disabled(monitor.authFailure != nil)
                        }
                    }
                }
            }

            field("镜像") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        choice("基础镜像 · PyTorch", selected: source == .base) { source = .base }
                        choice("我的镜像", selected: source == .mine) { source = .mine }
                    }
                    if source == .base { basePicker } else { privateList }
                }
            }

            if rule.pro {
                field("GPU 规格（CPU / 内存）") { specPicker }
            }

            field(rule.pro ? "卡数" : "卡数（单机）") {
                HStack(spacing: 6) {
                    ForEach(Self.cardSteps, id: \.self) { step in
                        choice("\(step) 卡", selected: cards == step) { cards = step }
                    }
                }
            }

            field(rule.pro ? "系统盘扩容（免费 30 GB 之外，按日计费）" : "数据盘扩容") {
                HStack(spacing: 6) {
                    ForEach(Self.diskSteps, id: \.self) { step in
                        choice(step == 0 ? "不扩容" : "\(step) GB", selected: expandGB == step) { expandGB = step }
                    }
                }
            }

            Text(summary)
                .scaledFont(size: 11)
                .foregroundStyle(AppTheme.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .buttonStyle(ActionButtonStyle(tint: .white))
                Button("开启（仅一次）") {
                    if let image = selected {
                        if rule.pro, let spec = selectedSpec {
                            model.enableProAutoCreate(ruleID: rule.id, accountID: accountID, image: image, spec: spec,
                                                      cards: cards, expandGB: expandGB)
                        } else if !rule.pro {
                            model.enableAutoCreate(ruleID: rule.id, accountID: accountID, image: image, cards: cards, expandGB: expandGB)
                        }
                    }
                    dismiss()
                }
                .buttonStyle(ActionButtonStyle(tint: AppTheme.amber, prominent: true))
                .disabled(!ready)
                .opacity(ready ? 1 : 0.5)
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(AppTheme.pageBackground)
        .task(id: "\(accountID)|\(reloads)") { await loadImages() }
        .task(id: "spec|\(accountID)|\(reloads)") { await loadSpecs() }
    }

    @ViewBuilder
    private var specPicker: some View {
        if loadingSpecs && specs.isEmpty {
            note("正在读取 \(rule.gpuName) 的 Pro 规格…")
        } else if let specError {
            failure(specError)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(specs) { spec in
                    let price = spec.hourlyPrice.map { String(format: " · ¥%.2f/卡·时", $0) } ?? ""
                    choice("\(spec.name)\(spec.resources.isEmpty ? "" : " · \(spec.resources)")\(price)",
                           selected: specID == spec.id) { specID = spec.id }
                }
            }
        }
    }

    private func loadSpecs() async {
        guard rule.pro else { return }
        specError = nil
        if Self.isDemo {
            specs = [AutoDLAPI.ProGPUSpec(id: 1, name: "基础规格", hourlyPrice: 3.03, resources: "4～8 核 / 20～40 GB")]
            specID = 1
            return
        }
        guard let monitor = model.monitors.first(where: { $0.id == accountID }) else { return }
        loadingSpecs = true
        defer { if !Task.isCancelled { loadingSpecs = false } }
        do {
            let result = try await monitor.fetchProCloneSpecs(gpuName: rule.gpuName)
            guard !Task.isCancelled else { return }
            specs = result
            if !result.contains(where: { $0.id == specID }) { specID = result.first?.id ?? 0 }
            if result.isEmpty { specError = "该型号暂无按量计费规格" }
        } catch {
            guard !Task.isCancelled else { return }
            specError = error.localizedDescription
        }
    }

    private var summary: String {
        if rule.pro {
            let image = selected.map { "镜像「\($0.name)」，" } ?? ""
            let price = selectedSpec?.hourlyPrice.map {
                String(format: "标价约 ¥%.2f/卡·时，%d 卡约 ¥%.2f/时（以下单时为准）。", $0, cards, $0 * Double(cards))
            } ?? ""
            let cuda = selected.map { "主机驱动需支持 CUDA ≥ \(String(format: "%.1f", Double(AutoDLAPI.proMachineCUDA(imageCUDA: $0.cuda)) / 10))。" } ?? ""
            return "\(rule.regionName) Pro 资源池（数据中心合计）空闲 \(rule.gpuName) ≥\(cards) 张时（包括现在已有的），用\(image)按量计费新建一台 \(cards) 卡 Pro，系统盘 \(30 + expandGB) GB，由 AutoDL 在数据中心内调度。\(cuda)\(price)"
                + "只下一单：库存被抢时最多重试 3 次；超时或结果未知时停止，等你核对订单。"
        }
        let image = selected.map { "镜像「\($0.name)」，" } ?? ""
        let price = cheapest.map { String(format: "本区当前最低约 ¥%.2f/卡·时，%d 卡约 ¥%.2f/时（以下单时为准）。", $0, cards, $0 * Double(cards)) } ?? ""
        return "\(rule.gpuName) 在 \(rule.regionName) 有单机 ≥\(cards) 张空卡时（包括现在已有的），用\(image)按量计费新建一台实例，选驱动能跑该 CUDA 的最便宜机器，新实例创建后立即开机计费。\(price)"
            + "只下一单：服务端明确返回库存不足时换机重试，总共最多 3 次；超时或结果未知时停止，等你核对订单。"
    }

    // MARK: Base image

    @ViewBuilder
    private var basePicker: some View {
        if loading && baseImages.isEmpty {
            note("正在读取基础镜像…")
        } else if let baseError {
            failure(baseError)
        } else if baseImages.isEmpty {
            note("没有读到 PyTorch 基础镜像。")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                level("PyTorch") {
                    ForEach(versions, id: \.self) { item in
                        choice(item, selected: version == item) { pickVersion(item) }
                    }
                }
                level("Python") {
                    ForEach(pythons, id: \.self) { item in
                        let image = baseImages.first { $0.frameworkVersion == version && $0.pythonLabel == item }
                        let text = image.map { $0.ubuntu.isEmpty ? $0.python : "\($0.python) · Ubuntu \($0.ubuntu)" } ?? item
                        choice(text, selected: pythonLabel == item) { pickPython(item) }
                    }
                }
                level("CUDA") {
                    ForEach(cudas) { image in
                        let tooNew = !runnable(image.cuda)
                        choice("\(image.cuda)\(image.isDesktop ? " 桌面" : "")\(tooNew ? " ⚠" : "")", selected: baseID == image.id) { baseID = image.id }
                            .help(tooNew ? "本区已扫描到的 \(rule.gpuName) 驱动最高支持 CUDA \(regionCUDA.map { String($0) } ?? "—")，用这个镜像会选不到能开机的机器" : "")
                    }
                }
                note(regionCUDA.map { "本区已扫描到的 \(rule.gpuName) 机器驱动最高支持 CUDA \(String($0))，超出的标 ⚠。" } ?? ""
                     + "下单时会跳过驱动低于镜像 CUDA 的机器；CUDA 选低一些，能抢的机器更多。")
            }
        }
    }

    private func runnable(_ cuda: String) -> Bool {
        guard let regionCUDA, let needed = Double(cuda) else { return true }
        return needed <= regionCUDA
    }

    private func pickVersion(_ item: String) {
        version = item
        pickPython(pythons.first { python in
            baseImages.contains { $0.frameworkVersion == item && $0.pythonLabel == python && runnable($0.cuda) }
        } ?? pythons.first)
    }

    private func pickPython(_ item: String?) {
        pythonLabel = item
        let options = cudas.filter { !$0.isDesktop }
        baseID = (options.first { runnable($0.cuda) } ?? options.first ?? cudas.first)?.id
    }

    /// Version strings like "2.12.1", "3.12(ubuntu22.04)" or "12.8", compared number by number.
    private static func newer(_ a: String, _ b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            (s.components(separatedBy: "(").first ?? s).split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return a > b
    }

    // MARK: Saved images

    @ViewBuilder
    private var privateList: some View {
        if loading && privateImages.isEmpty {
            note("正在读取镜像列表…")
        } else if let privateError {
            failure(privateError)
        } else if privateImages.isEmpty {
            note("这个账户还没有保存过镜像。可以改用上面的 PyTorch 基础镜像，或先在 AutoDL 控制台里「保存镜像」。")
        } else {
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(privateImages) { image in
                        imageRow(image)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
    }

    private func imageRow(_ image: AutoDLAPI.PrivateImage) -> some View {
        let selected = image.id == imageID
        let stored = image.storageRegion.isEmpty ? nil : model.market.canonicalSign(for: image.storageRegion)
        let storedName = stored.flatMap { model.market.groupName(for: $0) } ?? image.storageRegion
        return Button { imageID = image.id } label: {
            HStack(spacing: 10) {
                Text(selected ? "◉" : "○")
                    .foregroundStyle(selected ? AppTheme.amber : AppTheme.textTertiary)
                Text(image.name)
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                if !image.cuda.isEmpty {
                    Text("CUDA \(image.cuda)")
                        .foregroundStyle(runnable(image.cuda) ? AppTheme.textTertiary : AppTheme.amber)
                }
                Spacer(minLength: 4)
                if stored != nil {
                    Text(stored == rule.regionSign ? "存于本区" : "存于 \(storedName) · 首次创建较慢")
                        .foregroundStyle(stored == rule.regionSign ? AppTheme.mint : AppTheme.textTertiary)
                        .lineLimit(1)
                }
            }
            .scaledFont(size: 11.5)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.white.opacity(selected ? 0.06 : 0.025), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(selected ? AppTheme.amber.opacity(0.5) : AppTheme.border, lineWidth: 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Building blocks

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .scaledFont(size: 10.5, weight: .semibold)
                .foregroundStyle(AppTheme.textSecondary)
            content()
        }
    }

    /// One level of the base-image cascade: a caption and a wrapping row of choices.
    private func level<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(title)
                .scaledFont(size: 10.5)
                .foregroundStyle(AppTheme.textTertiary)
                .frame(width: 56, alignment: .leading)
                .padding(.top, 5)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
                content()
            }
        }
    }

    private func failure(_ message: String) -> some View {
        HStack(spacing: 10) {
            note("读取失败：\(message)", tint: AppTheme.rose)
            Button("重试") { reloads += 1 }
                .buttonStyle(ActionButtonStyle(tint: AppTheme.amber))
        }
    }

    private func note(_ text: String, tint: Color = AppTheme.textTertiary) -> some View {
        Text(text)
            .scaledFont(size: 11)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .scaledFont(size: 11, weight: .semibold)
                .foregroundStyle(selected ? AppTheme.amber : AppTheme.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .overlay {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(selected ? AppTheme.amber.opacity(0.6) : AppTheme.border, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func capture<T>(_ work: () async throws -> T) async -> Result<T, Error> {
        do { return .success(try await work()) } catch { return .failure(error) }
    }

    private func loadImages() async {
        baseID = nil
        imageID = nil
        baseImages = []
        privateImages = []
        baseError = nil
        privateError = nil
        if Self.isDemo {
            baseImages = [
                AutoDLAPI.BaseImage(id: "demo-base-1", framework: "PyTorch", frameworkVersion: "2.8.0", pythonLabel: "3.12(ubuntu22.04)", cuda: "12.8"),
                AutoDLAPI.BaseImage(id: "demo-base-2", framework: "PyTorch", frameworkVersion: "2.5.1", pythonLabel: "3.12(ubuntu22.04)", cuda: "12.4"),
                AutoDLAPI.BaseImage(id: "demo-base-3", framework: "PyTorch", frameworkVersion: "2.1.0", pythonLabel: "3.10(ubuntu22.04)", cuda: "12.1"),
                AutoDLAPI.BaseImage(id: "demo-base-4", framework: "PyTorch", frameworkVersion: "2.1.0", pythonLabel: "3.8(ubuntu20.04)", cuda: "11.8")
            ]
            privateImages = [
                AutoDLAPI.PrivateImage(id: "demo-image-1", name: "torch2.4-cu124-mytrain", cuda: "12.4", storageRegion: "beijing-b")
            ]
            if let first = versions.first { pickVersion(first) }
            return
        }
        guard let monitor = model.monitors.first(where: { $0.id == accountID }) else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        async let base = Self.capture { try await monitor.fetchBaseImages() }
        async let mine = Self.capture { try await monitor.fetchPrivateImages() }
        let (baseResult, mineResult) = await (base, mine)
        // A superseded load (account switched, retry pressed, sheet closed) must not write its "cancelled" over
        // the load that replaced it.
        guard !Task.isCancelled, monitor.id == accountID else { return }
        switch baseResult {
        case .success(let list):
            baseImages = list
            // Newest PyTorch whose CUDA the region's drivers can run; the summary names it before anything is ordered.
            if let first = versions.first(where: { item in
                baseImages.contains { $0.frameworkVersion == item && runnable($0.cuda) && !$0.isDesktop }
            }) ?? versions.first {
                pickVersion(first)
            }
        case .failure(let error):
            baseError = error.localizedDescription
        }
        switch mineResult {
        case .success(let list):
            privateImages = list
            // Only an unambiguous saved image is preselected.
            if list.count == 1 { imageID = list[0].id }
        case .failure(let error):
            privateError = error.localizedDescription
        }
    }
}

/// `◎ ● name  GPU ×n  [slots 2/8]  verdict  [action]`
private struct RegionInstanceRow: View {
    let instance: AutoDLInstance
    let isTarget: Bool
    let verdict: RegionPanel.Verdict
    let home: MarketMachine?
    let ownIdle: Int
    let targetTotal: Int?
    let onSelect: () -> Void

    @State private var hovered = false

    private var slotTotal: Int? { instance.homeTotal ?? home?.gpuNumber ?? targetTotal }
    private var slotIdle: Int { ownIdle }

    var body: some View {
        HStack(spacing: 14) {
            Text(isTarget ? "◎" : " ")
                .foregroundStyle(AppTheme.mint)
                .frame(width: 12)
            Text(instance.isNoCardMode ? "◌" : "●")
                .scaledFont(size: 10)
                .foregroundStyle(instance.statusTint)
            VStack(alignment: .leading, spacing: 2) {
                Text(instance.name)
                    .fontWeight(.semibold)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                Text("\(instance.gpuName) ×\(instance.gpuCount)\(instance.isNoCardMode ? " · 无卡" : "")")
                    .scaledFont(size: 10.5)
                    .foregroundStyle(AppTheme.textTertiary)
                    .lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)

            slotBar
                .frame(width: 190, alignment: .leading)

            Text(verdict.label)
                .fontWeight(.semibold)
                .foregroundStyle(verdict.tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 8)

            InstancePowerButton(instance: instance)
        }
        .scaledFont(size: 12)
        .monospacedDigit()
        .padding(.vertical, 8)
        .background(.white.opacity(isTarget ? 0.035 : (hovered ? 0.025 : 0)))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .help("主机 \(instance.machineID.isEmpty ? "待同步" : instance.machineID) · \(instance.chargeLabel)\n释放 \(instance.releaseLabel)\n内存 \(instance.memoryFreeLabel) · 存储 \(instance.storageFreeLabel) 剩余\n点击设为监控目标")
    }

    /// Home machine's cards: how many of them are idle right now.
    @ViewBuilder
    private var slotBar: some View {
        if instance.holdsGPU {
            Text("占用中")
                .foregroundStyle(AppTheme.textTertiary)
        } else if let total = slotTotal, total > 0 {
            let idle = slotIdle
            HStack(spacing: 8) {
                AsciiBar(
                    fraction: Double(idle) / Double(total),
                    cells: total,
                    tint: idle >= instance.gpuCount ? AppTheme.mint : AppTheme.textTertiary,
                    size: 12
                )
                Text("\(idle)/\(total)")
                    .foregroundStyle(idle >= instance.gpuCount ? AppTheme.mint : AppTheme.textTertiary)
            }
            .help("本机共 \(total) 张卡，现在空闲 \(idle) 张")
        } else {
            Text(instance.homeIdle == nil && home == nil ? "本机 0 空闲" : "—")
                .foregroundStyle(AppTheme.textTertiary)
        }
    }
}
