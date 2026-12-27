import SwiftUI
import UniformTypeIdentifiers

struct OpenShoppingPageAction {
    let perform: @MainActor () -> Void

    @MainActor func callAsFunction() { perform() }
}

struct SendShoppingTrackingAction {
    let perform: @MainActor ([ShoppingItem], [Int: Set<String>]) async throws -> String
}

struct DismantleSourceToggles: View {
    @Binding var selection: DismantleSourceFilter
    @Binding var repeatableOnly: Bool

    var body: some View {
        Toggle("仅看商店", isOn: toggle(.shops))
            .accessibilityIdentifier("dismantle-shops-only")
        Toggle("仅看怪物掉落", isOn: toggle(.monsters))
            .accessibilityIdentifier("dismantle-monsters-only")
        if selection == .monsters {
            Toggle("仅能重复刷取", isOn: $repeatableOnly)
                .accessibilityIdentifier("dismantle-repeatable-only")
        }
    }

    private func toggle(_ mode: DismantleSourceFilter) -> Binding<Bool> {
        Binding(get: { selection == mode }, set: { selection = $0 ? mode : .all })
    }
}

extension EnvironmentValues {
    @Entry var openShoppingPage = OpenShoppingPageAction {}
    @Entry var guildSaveProgress: GuildTaskSave.Progress? = nil
    @Entry var sendShoppingTracking: SendShoppingTrackingAction? = nil
}

extension Entry {
    var supportsShopping: Bool {
        let module = Module.forEntry(self)
        return module == .material || module == .weapon || module == .monster || kind == "饰品" || kind == "配方"
    }
}

struct ShoppingShortcut: ToolbarContent {
    var action: (() -> Void)? = nil

    var body: some ToolbarContent {
        WikiTrailingToolbarItem(pinned: true) {
            ShoppingShortcutButton(action: action)
        }
    }
}

private struct ShoppingShortcutButton: View {
    let action: (() -> Void)?
    @Environment(\.openShoppingPage) private var openShoppingPage

    var body: some View {
        Button("打开素材清单", systemImage: "cart") {
            if let action { action() } else { openShoppingPage() }
        }
        .accessibilityIdentifier("open-shopping-list")
    }
}

struct ShoppingAddButton: View {
    let items: [ShoppingItem]
    var incompleteSteps = 0
    @Environment(\.openShoppingPage) private var openShoppingPage
    @State private var presented = false
    @State private var viewAfterDismiss = false

    var body: some View {
        Button {
            WikiHaptics.selection()
            presented = true
        } label: {
            Image(systemName: "cart.badge.plus").frame(minWidth: 32, minHeight: 32)
        }
        .accessibilityLabel(items.contains { $0.hunt != nil } ? "追踪怪物" : "加入素材清单")
        .disabled(items.isEmpty)
        .sheet(isPresented: $presented, onDismiss: {
            if viewAfterDismiss {
                viewAfterDismiss = false
                openShoppingPage()
            }
        }) {
            ShoppingAddForm(items: items, incompleteSteps: incompleteSteps) {
                viewAfterDismiss = true
                presented = false
            }
        }
    }
}

struct GuildCartAddMenu<Label: View>: View {
    let materials: [ShoppingItem]
    let hunts: [ShoppingItem]
    let add: ([ShoppingItem]) -> Void
    @ViewBuilder let label: () -> Label

    var body: some View {
        WikiDropdown(title: "加入素材清单", label: label) { select in
            WikiDropdownRow(title: "素材和讨伐", icon: "cart.badge.plus") { select { add(materials + hunts) } }
                .disabled(materials.isEmpty || hunts.isEmpty)
            WikiDropdownRow(title: "仅素材", icon: "shippingbox") { select { add(materials) } }
                .disabled(materials.isEmpty)
            WikiDropdownRow(title: "仅讨伐", icon: "scope") { select { add(hunts) } }
                .disabled(hunts.isEmpty)
        }
        .disabled(materials.isEmpty && hunts.isEmpty)
    }
}

private struct ShoppingDraftRow: Identifiable {
    let item: ShoppingItem
    var id: String { item.id }
    var selected: Bool
    var text: String

    var value: ShoppingItem? {
        var value = item
        if text.isEmpty && item.unknown { return value }
        guard let number = Int(text), number > 0 else { return nil }
        value.quantity = number
        value.unknown = item.unknown && text == String(item.quantity)
        return value
    }
}

struct ShoppingPage: View {
    let catalog: Catalog
    let latestSave: TeammateSave?
    let refreshSave: () -> Void
    let readPreparationSave: () async -> TeammateSave?
    let back: () -> Void
    @Environment(WikiBookmarks.self) private var bookmarks
    @State private var path: [Route] = []
    @State private var quest: ShoppingQuest?

    var body: some View {
        ZStack {
            NavigationStack(path: $path) {
                ShoppingListView(catalog: catalog, latestSave: latestSave, open: { path.append($0) }, openQuest: { quest = ShoppingQuest(id: $0) },
                                 refreshSave: refreshSave, readPreparationSave: readPreparationSave)
                    .navigationTitle("素材清单")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("返回", systemImage: "chevron.backward", action: back)
                        }
                    }
                    .navigationDestination(for: Route.self) { route in
                        article(route, open: { path.append($0) }, openQuest: { quest = ShoppingQuest(id: $0) })
                    }
            }
            .questLinks { quest = ShoppingQuest(id: $0) }
            .opacity(quest == nil ? 1 : 0)
            .accessibilityHidden(quest != nil)
            .allowsHitTesting(quest == nil)
            if let source = quest, let content = WalkthroughContent.bundled {
                WalkthroughView(content: content, maps: catalog.walkthroughMapLinks(), bookmarks: bookmarks,
                                directory: true, destination: .quest(source.id), close: { quest = nil }) { route, open, openQuest in
                    article(route, open: open, openQuest: openQuest)
                }
            }
        }
        .environment(\.openShoppingPage, OpenShoppingPageAction {
            quest = nil
            path.removeAll()
        })
    }

    @ViewBuilder private func article(_ route: Route, open: @escaping (Route) -> Void,
                                      openQuest: @escaping (String) -> Void) -> some View {
        if let visible = catalog.visibleRoute(route), let entry = catalog.entry(for: visible.id) {
            ShoppingArticle(entry: entry, route: visible, catalog: catalog, open: open, openQuest: openQuest)
        }
    }
}

private struct ShoppingAddForm: View {
    let incompleteSteps: Int
    let viewList: () -> Void
    @Environment(ShoppingStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft: [ShoppingDraftRow]
    @State private var added = false
    private var tracksMonster: Bool { draft.contains { $0.item.hunt != nil } }

    init(items: [ShoppingItem], incompleteSteps: Int, viewList: @escaping () -> Void) {
        self.incompleteSteps = incompleteSteps
        self.viewList = viewList
        _draft = State(initialValue: items.map {
            ShoppingDraftRow(item: $0, selected: !$0.prerequisite, text: $0.quantity > 0 ? String($0.quantity) : "")
        })
    }

    var body: some View {
        NavigationStack {
            addForm
                .navigationTitle(tracksMonster ? "追踪怪物" : "加入素材清单")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                    ShoppingShortcut(action: viewList)
                }
        }
    }

    private var addForm: some View {
        Form {
            if added {
                Label("已加入素材清单", systemImage: "checkmark.circle.fill")
                Button("查看清单", action: viewList)
                Button("完成") { dismiss() }
            } else {
                if incompleteSteps > 0 { Text("\(incompleteSteps) 步素材未收录，仅加入已知材料。") }
                ForEach([false, true], id: \.self) { requirement in
                    if draft.contains(where: { $0.item.prerequisite == requirement }) {
                        Section(requirement ? "图纸与改造卷" : tracksMonster ? "讨伐目标" : "素材") {
                            ForEach($draft) { $row in
                                if row.item.prerequisite == requirement {
                                    let layout = typeSize.isAccessibilitySize
                                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                        : AnyLayout(HStackLayout(spacing: 16))
                                    layout {
                                        Button {
                                            row.selected.toggle()
                                        } label: {
                                            HStack(spacing: 9) {
                                                Image(systemName: row.selected ? "checkmark.circle.fill" : "circle")
                                                    .foregroundStyle(row.selected ? Palette.blue : Palette.secondaryInk)
                                                    .accessibilityHidden(true)
                                                ReferenceItemTitle(title: row.item.name, id: row.item.id)
                                                    .multilineTextAlignment(.leading)
                                                if row.item.hunt == nil {
                                                    MaterialLimitBadge(item: row.item.id)
                                                    MaterialProgressBadge(item: row.item.id)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityAddTraits(row.selected ? .isSelected : [])
                                        if !requirement {
                                            TextField("数量待填", text: $row.text)
                                                .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                                                .textFieldStyle(.roundedBorder)
                                                .frame(width: typeSize.isAccessibilitySize ? nil : 80)
                                                .accessibilityLabel(row.item.name + (tracksMonster ? "目标击杀数" : "目标数量"))
                                        }
                                    }
                                    if row.item.unknown { Text("数量未完整收录").font(CodexType.small) }
                                }
                            }
                        }
                    }
                }
                Button("加入清单") {
                    store.add(draft.filter(\.selected).compactMap(\.value))
                    WikiHaptics.selection()
                    added = true
                }.disabled(!draft.contains(where: \.selected) || draft.contains { $0.selected && $0.value == nil })
            }
        }
    }
}

private struct ShoppingQuest: Identifiable { let id: String }

private struct ShoppingArticle: View {
    let entry: Entry
    let route: Route
    let catalog: Catalog
    let open: (Route) -> Void
    let openQuest: (String) -> Void
    @Environment(WikiBookmarks.self) private var bookmarks
    @Environment(\.guildSaveProgress) private var guildProgress
    @State private var state = ArticleState()

    var body: some View {
        Article(entry: entry, point: route.point, weaponTree: route.weaponTree, catalog: catalog,
                open: open, openQuest: openQuest, state: $state)
            .toolbar {
                if entry.supportsShopping { ShoppingShortcut() }
                if Module.forEntry(entry) == .material {
                    WikiTrailingToolbarItem {
                        ShoppingAddButton(items: [.init(id: entry.id, name: entry.name, quantity: 1)])
                    }
                } else if entry.kind == "怪物" {
                    WikiTrailingToolbarItem {
                        ShoppingAddButton(items: [catalog.monsterHunt(entry, progress: guildProgress)])
                    }
                }
                WikiTrailingToolbarItem(pinned: !entry.supportsShopping) {
                    WikiBookmarkButton(record: WikiBookmark(entry: entry, weaponTree: route.weaponTree), bookmarks: bookmarks)
                }
            }
    }
}

private struct ShoppingCSV: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]
    let data: Data

    init(rows: [[String]]) {
        let lines = rows.map { row in
            row.map { field in
                "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }.joined(separator: ",")
        }
        data = Data(("\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = bytes
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct ShoppingListView: View {
    @Environment(ShoppingStore.self) private var store
    @AppStorage(TeammateSave.folderBookmarkKey) private var saveFolder = Data()
    @State private var plan: ShoppingPlan?
    @State private var edit: ShoppingItem?
    @State private var quantity = ""
    @State private var pickingGameFolder = false
    @State private var explainingGameFolder = false
    @State private var gameSyncError = false
    @State private var syncing = false
    @State private var csvDocument: ShoppingCSV?
    @State private var exportingCSV = false
    @State private var exportError: String?
    @State private var confirmingClearCart = false
    @State private var teammateImportSave: TeammateSave?
    @State private var bulkImportCount: Int?
    @State private var preparingEquipment = false
    @State private var equipmentPreparationMessage: String?
    let catalog: Catalog
    let latestSave: TeammateSave?
    let open: (Route) -> Void
    let openQuest: (String) -> Void
    let refreshSave: () -> Void
    let readPreparationSave: () async -> TeammateSave?

    private enum Tab: String, CaseIterable { case route = "路线", items = "清单", currentMap = "当前地图" }
    private enum Destination: Hashable { case purchase(String), stop(String), other }
    private struct PlanInput: Equatable {
        let items: [ShoppingItem]
        let saveID: UUID?
        let levelPreference: ShoppingLevelPreference
        let prefersMonsterCount: Bool
        let purchaseOptions: ShoppingPurchaseOptions
    }
    private struct CurrentMapInput: Equatable {
        let code: String
        let items: [ShoppingItem]
        let progressID: UUID?
    }
    @State private var tab = Tab.route
    @AppStorage("shopping.route.prefersHighLevel") private var legacyPrefersHighLevel = false
    @AppStorage("shopping.route.levelPreference") private var savedLevelPreference: ShoppingLevelPreference?
    @AppStorage(DismantleSourceFilter.storageKey) private var dismantleSource = DismantleSourceFilter.initial
    @AppStorage(DismantleSourceFilter.repeatableOnlyKey) private var repeatableDismantleDropsOnly = false
    @AppStorage("shopping.route.prefersMonsterCount") private var prefersMonsterCount = false
    @AppStorage("shopping.route.includesTradeLocked") private var includesTradeLocked = false
    @State private var selectedItem: String?
    @State private var destination: Destination?
    @State private var highlights: [String: Set<String>] = [:]
    @State private var currentRegion: ShoppingCurrentRegion?
    @State private var selectedSubmap: String?
    @State private var currentMapHighlights: Set<String> = []
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.materialSaveProgress) private var saveProgress

    private var guildProgress: GuildTaskSave.Progress? { latestSave?.guildTasks }
    private var pending: [ShoppingItem] { store.routeItems(guildProgress: guildProgress) }
    private var levelPreference: ShoppingLevelPreference {
        savedLevelPreference ?? (legacyPrefersHighLevel ? .high : .none)
    }
    private var planInput: PlanInput {
        PlanInput(items: pending, saveID: saveProgress?.snapshotID, levelPreference: levelPreference,
                  prefersMonsterCount: prefersMonsterCount, purchaseOptions: ShoppingPurchaseOptions(dismantleSource: dismantleSource, includesTradeLocked: includesTradeLocked,
                    repeatableDismantleDropsOnly: dismantleSource == .monsters && repeatableDismantleDropsOnly))
    }
    private var showsEmptyList: Bool { store.isCartEmpty && (!store.usesLANTracking || store.gameTracking != nil) }
    private var savedMap: String? { saveProgress?.maps.currentMap.map(WikiMapIndex.shared.canonical) }
    private var visibleRegion: ShoppingCurrentRegion? {
        guard let region = currentRegion, region.currentMap == savedMap,
              region.itemIDs == Set(pending.map(\.id)), region.progressID == saveProgress?.snapshotID else { return nil }
        return region
    }
    private var submap: ShoppingCurrentRegion.Submap? {
        guard let maps = visibleRegion?.submaps else { return nil }
        return maps.first(where: { $0.id == selectedSubmap }) ?? maps.first
    }

    var body: some View {
        let planInput = self.planInput
        let pending = planInput.items
        let progress = saveProgress
        let guildProgress = self.guildProgress
        let currentMapInput = tab == .currentMap && !pending.isEmpty
            ? savedMap.map { CurrentMapInput(code: $0, items: pending, progressID: progress?.snapshotID) } : nil
        WorkspaceLayout { proxy, regular in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let fold = proxy.wikiActiveFoldFrame
            if let fold, !fold.isNull, fold.height > fold.width, fold.minX > 0, fold.maxX < bounds.width {
                HStack(spacing: 0) {
                    sidebar.frame(width: fold.minX)
                    Color.clear.frame(width: fold.width).accessibilityHidden(true)
                    detail.frame(width: bounds.width - fold.maxX)
                }
            } else if let fold, !fold.isNull, fold.width > fold.height, fold.minY > 0, fold.maxY < bounds.height {
                VStack(spacing: 0) {
                    detail.padding(.bottom, WikiPaneStyle.foldSpacing).frame(height: fold.minY)
                    Color.clear.frame(height: fold.height).accessibilityHidden(true)
                    sidebar.padding(.top, WikiPaneStyle.foldSpacing).frame(height: bounds.height - fold.maxY)
                }
            } else if regular && bounds.width >= 550 {
                HStack(spacing: 0) {
                    sidebar.frame(width: min(bounds.width * 0.43, max(typeSize.isAccessibilitySize ? 265 : 210, bounds.width / 3)))
                    Divider()
                    detail
                }
            } else {
                VStack(spacing: 0) {
                    tabPicker.padding(.horizontal, 12)
                    switch tab {
                    case .items: itemsList(compact: true)
                    case .route:
                        routeOptions.padding(.horizontal, WikiPaneStyle.detailInset)
                        compactRoute
                    case .currentMap: compactCurrentMap
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(tab == .currentMap || (!store.usesLANTracking && store.gameFolder == nil && !saveFolder.isEmpty)
                       ? "读取最新存档" : "读取游戏追踪", systemImage: "arrow.trianglehead.clockwise") {
                    if tab == .currentMap, store.usesLANTracking || !saveFolder.isEmpty {
                        refreshSave()
                        WikiHaptics.selection()
                    } else if store.usesLANTracking {
                        store.includeGameTracking()
                        refreshSave()
                        tab = .items
                        WikiHaptics.selection()
                    } else if let folder = store.gameFolder {
                        if tab != .currentMap { store.includeGameTracking() }
                        refreshGameTracking(folder, manual: true)
                    } else if !saveFolder.isEmpty {
                        refreshSave()
                        WikiHaptics.selection()
                    } else {
                        explainingGameFolder = true
                    }
                }
                .disabled(syncing)
                .contextMenu {
                    if !store.usesLANTracking {
                        Button("重新选择游戏文件夹", systemImage: "folder") { explainingGameFolder = true }
                    }
                }
            }
        }
        .fileExporter(isPresented: $exportingCSV, document: csvDocument, contentType: .commaSeparatedText,
                      defaultFilename: "素材清单") { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
        }
        .alert("导出失败", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button("好") { exportError = nil }
        } message: { Text(exportError ?? "") }
        .sheet(item: $teammateImportSave) { save in
            ShoppingTeammatePicker(save: save) { needs in
                recordBulkImport(store.coverTeammateNeeds(needs, save: save))
            }
            .environment(\.materialSaveProgress, save.progress)
            .presentationDetents([.large])
        }
        .alert("清空购物车？", isPresented: $confirmingClearCart) {
            Button("清空", role: .destructive) {
                preparingEquipment = false
                equipmentPreparationMessage = nil
                store.clearCart()
                bulkImportCount = nil
                WikiHaptics.selection()
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let game = store.gameTracking, !game.items.isEmpty {
                Text("将清除这份清单中的所有条目。点「读取游戏追踪」可重新加入游戏里的追踪条目。")
            } else {
                Text("将移除清单中的全部条目，包括已完成的条目。")
            }
        }
        .alert("连接游戏素材追踪", isPresented: $explainingGameFolder) {
            Button("选择文件夹") { pickingGameFolder = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("在游戏中读档并回到可操作画面。在「我的 iPhone」中选择游戏文件夹（THE LAST REMNANT Mod），即可一并读取素材追踪和存档进度。也可单独选择「素材追踪」文件夹。")
        }
        .fileImporter(isPresented: $pickingGameFolder, allowedContentTypes: [.folder]) { result in
            do {
                refreshGameTracking(try GameMaterialTracking.bookmark(for: result.get()), manual: true)
            } catch {
                if (error as NSError).code != NSUserCancelledError { gameSyncError = true }
            }
        }
        .alert("读取游戏追踪失败", isPresented: $gameSyncError) {
            Button("重新选择文件夹") { explainingGameFolder = true }
            Button("好", role: .cancel) {}
        } message: {
            Text("请打开支持同步的游戏版本，读档进入可操作画面，再选择游戏文件夹或其中的「素材追踪」。已有清单会保留。")
        }
        .task(id: scenePhase) {
            if scenePhase == .active, !store.usesLANTracking, let folder = store.gameFolder {
                refreshGameTracking(folder, manual: false)
            }
        }
        .task(id: preparingEquipment) {
            guard preparingEquipment else { return }
            guard let snapshot = await readPreparationSave() else {
                guard !Task.isCancelled else { return }
                preparingEquipment = false
                equipmentPreparationMessage = "读取最新存档失败，请检查存档连接后重试。"
                return
            }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) {
                EquipmentPreparation.bundled?.missing(for: snapshot)
            }.value
            guard !Task.isCancelled else { return }
            preparingEquipment = false
            if let result {
                store.replaceEquipmentPreparation(result.items)
                bulkImportCount = nil
                let count = result.items.count
                let summary = count == 0 ? "当前阵容的制作素材已齐" : "已按当前阵容更新 \(count) 项二周目备料"
                let acquisitions = result.equipmentToAcquire
                equipmentPreparationMessage = acquisitions == 0 ? summary : summary + "。另有 \(acquisitions) 种武器底材需另行取得。"
                WikiHaptics.selection()
                if let equipmentPreparationMessage {
                    AccessibilityNotification.Announcement(equipmentPreparationMessage).post()
                }
            } else {
                equipmentPreparationMessage = "暂时无法读取当前阵容的备料数据。"
            }
        }
        .onChange(of: tab) { _, newTab in
            if newTab == .currentMap { refreshSave() }
        }
        .task(id: currentMapInput) {
            guard let input = currentMapInput, visibleRegion == nil else { return }
            let worker = Task.detached(priority: .userInitiated) {
                ShoppingCurrentRegion(currentMap: input.code, items: input.items, database: book,
                                      progress: progress, guildProgress: guildProgress)
            }
            let region = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, savedMap == input.code,
                  self.pending == input.items, saveProgress?.snapshotID == input.progressID else { return }
            if currentRegion?.currentMap != input.code { selectedSubmap = nil }
            currentMapHighlights = []
            currentRegion = region
        }
        .task(id: planInput) {
            let input = planInput
            plan = nil
            guard !input.items.isEmpty else {
                destination = nil
                selectedItem = nil
                highlights.removeAll()
                return
            }
            let worker = Task.detached(priority: .userInitiated) {
                guard !Task.isCancelled else { return }
                let sources = ShoppingSources(items: input.items, database: book, progress: progress,
                                              guildProgress: guildProgress, purchaseOptions: input.purchaseOptions)
                let optimizer = ShoppingOptimizer(sources, levelPreference: input.levelPreference,
                                                  prefersMonsterCount: input.prefersMonsterCount, progress: progress)
                guard !Task.isCancelled else { return }
                let first = optimizer.greedy()
                let preview = {
                    var result = optimizer.itinerary(maps: first, proven: false)
                    result.sourceChoices = [:]
                    return result
                }()
                await MainActor.run {
                    if !Task.isCancelled, input == self.planInput { plan = preview }
                }
                let (maps, exact) = optimizer.optimize(initial: first)
                guard !Task.isCancelled else { return }
                let final = optimizer.itinerary(maps: maps, proven: exact)
                await MainActor.run {
                    if !Task.isCancelled, input == self.planInput { installFinalPlan(final) }
                }
            }
            await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        }
        .sheet(item: $edit) { item in
            NavigationStack {
                Form { TextField(item.hunt == nil ? "目标数量" : "目标击杀数", text: $quantity).keyboardType(.numberPad) }
                    .navigationTitle(item.name)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("取消") { edit = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                if let n = Int(quantity), n > 0 { store.setQuantity(n, for: item.id); edit = nil }
                            }.disabled((Int(quantity) ?? 0) < 1)
                        }
                    }
            }.presentationDetents([.medium])
        }
    }

    private func refreshGameTracking(_ folder: Data, manual: Bool) {
        guard !syncing else { return }
        let hasSaveFolder = !saveFolder.isEmpty
        if manual && hasSaveFolder { refreshSave() }
        syncing = true
        Task { @MainActor in
            defer { syncing = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try GameMaterialTracking.read(bookmark: folder)
                }.value
                store.updateGameTracking(result.snapshot, folder: result.bookmark)
                if result.containsSave && saveFolder.isEmpty { saveFolder = result.bookmark }
                if manual {
                    if !hasSaveFolder { refreshSave() }
                    if tab != .currentMap { tab = .items }
                    WikiHaptics.selection()
                }
            } catch {
                if manual { gameSyncError = true }
            }
        }
    }

    private var tabPicker: some View {
        Picker("素材清单视图", selection: $tab) {
            ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .padding(.vertical, 8)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            tabPicker.padding(.horizontal, WikiPaneStyle.sidebarInset)
                .onChange(of: tab) { _, newTab in
                    if newTab == .items, let id = selectedItem ?? pending.first?.id {
                        selectedItem = id
                        if let plan { locate(id, in: plan) }
                    }
                    if newTab == .route { selectedItem = nil }
                }
            if tab == .route {
                routeOptions.padding(.horizontal, WikiPaneStyle.sidebarInset)
            }
            if tab == .items {
                itemsList(compact: false)
            } else if tab == .currentMap {
                currentMapSidebar
            } else if let plan, !pending.isEmpty {
                List {
                    if !plan.purchases.isEmpty {
                        Section("商店采购") {
                            ForEach(plan.purchases) { purchase in
                                destinationButton(.purchase(purchase.id), title: Text(purchase.title), in: plan) {
                                    Text(combined(purchase.district, "\(purchase.items.count) 种素材"))
                                }
                            }
                        }
                        .listSectionSeparator(.hidden)
                    }
                    if !plan.stops.isEmpty {
                        Section(routeTitle(plan)) {
                            ForEach(plan.stops) { stop in
                                let materials = pending.filter { stop.contains(item: $0.id) }
                                    .enumerated().reduce(Text("")) { title, item in
                                        let entry = item.element
                                        let nameText = Palette.referenceTitle(entry.name, id: entry.id)
                                        var name = Text("\(nameText) \(entry.amount)")
                                        if let saveProgress, MaterialProgressRules.bundled.isMissingDropBook(
                                            for: entry.id, drops: stop.monsterDrops(for: entry.id), progress: saveProgress
                                        ) {
                                            let lock = Text(Image(systemName: "lock.fill")).foregroundColor(Palette.gold)
                                            name = Text("\(name) \(lock)")
                                        }
                                        return Text("\(title)\(item.offset == 0 ? "" : "、")\(name)")
                                    }
                                destinationButton(.stop(stop.id), title: materials, in: plan) {
                                    Text(stop.displayPlace)
                                }
                            }
                        }
                        .listSectionSeparator(.hidden)
                    }
                    if hasOther(plan) {
                        destinationButton(.other, title: Text("其他获取途径"), in: plan) { EmptyView() }
                    }
                }.shoppingSidebarList()
            } else {
                routeStatus
            }
        }
        .background(Palette.sidebar)
    }

    private func destinationButton<Subtitle: View>(_ target: Destination, title: Text, in plan: ShoppingPlan,
                                                    @ViewBuilder subtitle: () -> Subtitle) -> some View {
        let selected = current(in: plan) == target
        return Button {
            selectedItem = nil
            destination = target
            WikiHaptics.selection()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                title.font(CodexType.body.weight(.semibold))
                subtitle().font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
            .wikiSidebarRow(selected: selected)
        }
        .buttonStyle(.plain)
        .shoppingSidebarRow()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var listGroups: [(title: String, items: [ShoppingItem], equipment: Bool)] {
        [("待取得", store.items.filter { $0.hunt == nil && !$0.done }, false),
         ("二周目备料", store.equipmentItems, true),
         ("待讨伐", store.items.filter { $0.hunt != nil && !$0.isDone(in: guildProgress) }, false),
         ("已完成", store.items.filter { $0.isDone(in: guildProgress) }, false)]
    }

    private func exportCurrentList() {
        var rows = [["分组", "名称", "数量", "数量说明", "已讨伐", "状态"]]
        func append(_ item: ShoppingItem, group: String) {
            let kills = item.kills(in: guildProgress)
            rows.append([group, item.name, item.unknown && item.quantity == 0 ? "" : String(item.quantity),
                         item.unknown ? (item.quantity == 0 ? "待确认" : "至少") : "",
                         kills.map(String.init) ?? "", item.isDone(in: guildProgress) ? "已完成" : "未完成"])
        }
        for tracked in store.gameTracking?.items ?? [] {
            append(tracked.shoppingItem, group: store.usesLANTracking ? "Mac 游戏追踪" : "游戏追踪")
        }
        for group in listGroups {
            for item in group.items { append(item, group: group.title) }
        }
        csvDocument = ShoppingCSV(rows: rows)
        exportingCSV = true
    }

    private func itemsList(compact: Bool) -> some View {
        List {
            if showsEmptyList {
                VStack(alignment: .leading, spacing: 8) {
                    emptyCartIntro
                    Divider()
                    VStack(spacing: 0) { bulkImportButtons(inCard: true) }
                    bulkImportNote
                }
                .wikiDetailCard()
                .shoppingSidebarRow()
            } else {
                bulkImportSection
            }
            if !store.isCartEmpty {
                Button(action: exportCurrentList) {
                    Label("导出 CSV", systemImage: "square.and.arrow.up")
                        .font(CodexType.body.weight(.semibold))
                        .wikiSidebarRow()
                }
                .buttonStyle(.plain)
                .shoppingSidebarRow()
                Button(role: .destructive) {
                    confirmingClearCart = true
                } label: {
                    Label("清空购物车", systemImage: "trash")
                        .font(CodexType.body.weight(.semibold))
                        .foregroundStyle(.red)
                        .wikiSidebarRow()
                }
                .buttonStyle(.plain)
                .shoppingSidebarRow()
            }
            if store.usesLANTracking && store.gameTracking == nil {
                Section("Mac 游戏追踪") {
                    Text("等待 Mac 游戏提供素材追踪").foregroundStyle(Palette.secondaryInk)
                }
            }
            if let game = store.gameTracking, !game.items.isEmpty {
                Section {
                    ForEach(game.items.map(\.shoppingItem)) { item in
                        Button {
                            showItem(item, compact: compact)
                        } label: {
                            HStack {
                                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                shoppingItemTitle(item)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(item.done ? "已齐" : item.unknown ? "数量待游戏确认" : "缺 \(item.quantity)")
                                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                            }
                            .wikiSidebarRow(selected: selectedItem == item.id)
                        }
                        .buttonStyle(.plain)
                        .shoppingSidebarRow()
                        .accessibilityAddTraits(selectedItem == item.id ? .isSelected : [])
                        .contextMenu { Button("素材详情") { open(Route(id: item.id)) } }
                    }
                } header: {
                    Text(store.usesLANTracking ? "Mac 游戏追踪" : "游戏追踪")
                } footer: {
                    Text("游戏记录更新于 \(game.date.formatted(date: .abbreviated, time: .shortened))")
                }
                .listSectionSeparator(.hidden)
            }
            ForEach(listGroups, id: \.title) { group in
                itemSection(group.title, items: group.items, compact: compact, equipmentPreparation: group.equipment)
            }
        }
        .shoppingSidebarList()
    }

    private var bulkImportSection: some View {
        Section {
            bulkImportButtons(inCard: false)
        } footer: {
            bulkImportNote
        }
        .listSectionSeparator(.hidden)
    }

    @ViewBuilder private func bulkImportButtons(inCard: Bool) -> some View {
        let taskIDs = guildProgress?.inProgress.sorted() ?? []
        let guildMaterials = catalog.guildCollection(in: taskIDs, progress: guildProgress, materialsOnly: true)
        let guildHunts = catalog.guildHunts(in: taskIDs, progress: guildProgress)
        bulkImportButton("加入队友需求", icon: "person.2", indicator: "chevron.right", inCard: inCard,
                         enabled: latestSave?.teammates.isEmpty == false) { teammateImportSave = latestSave }
            .accessibilityIdentifier("cart-import-teammate-needs")
        if inCard { Divider() }
        bulkImportButton(preparingEquipment ? "正在计算备料" : "加入当前队伍的二周目备料",
                         icon: "hammer", indicator: "plus", inCard: inCard,
                         enabled: latestSave?.progress.inventory != nil && !preparingEquipment) {
            equipmentPreparationMessage = nil
            bulkImportCount = nil
            preparingEquipment = true
        }
        .accessibilityIdentifier("cart-import-equipment-preparation")
        .accessibilityHint("按存档中的出战队伍和公共库存计算。含拉修两把踏鞴刀和优先饰品。")
        if inCard { Divider() }
        let guildMenu = GuildCartAddMenu(materials: guildMaterials, hunts: guildHunts) { items in
            store.add(items, asMinimum: true)
            recordBulkImport(Set(items.map(\.id)).count)
        } label: {
            bulkImportLabel("加入未完成的公会任务目标", icon: "scroll", indicator: "chevron.up.chevron.down",
                            inCard: inCard, enabled: !guildMaterials.isEmpty || !guildHunts.isEmpty)
        }
        .accessibilityIdentifier("cart-import-guild-materials")
        .accessibilityHint(guildProgress == nil ? "读取存档后可加入未完成目标" : "加入当前存档中已解锁且未完成的素材和讨伐目标")
        .buttonStyle(.plain)
        if inCard { guildMenu } else { guildMenu.shoppingSidebarRow() }
    }

    @ViewBuilder private func bulkImportButton(_ title: String, icon: String, indicator: String, inCard: Bool,
                                               enabled: Bool, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            bulkImportLabel(title, icon: icon, indicator: indicator, inCard: inCard, enabled: enabled)
        }
        .disabled(!enabled)
        .buttonStyle(.plain)
        if inCard { button } else { button.shoppingSidebarRow() }
    }

    @ViewBuilder private func bulkImportLabel(_ title: String, icon: String, indicator: String, inCard: Bool,
                                              enabled: Bool) -> some View {
        let label = Label(title, systemImage: icon).font(CodexType.body.weight(.semibold))
        if inCard {
            HStack(spacing: 8) {
                label.foregroundStyle(enabled ? Palette.blue : Palette.secondaryInk)
                Spacer(minLength: 8)
                Image(systemName: indicator).font(CodexType.label)
                    .foregroundStyle(Palette.secondaryInk).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        } else { label.wikiSidebarRow() }
    }

    @ViewBuilder private var bulkImportNote: some View {
        if let equipmentPreparationMessage {
            Text(equipmentPreparationMessage).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        } else if let bulkImportCount {
            Text("已加入 \(bulkImportCount) 项").font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        } else if latestSave == nil {
            Text("读取游戏存档后可加入队友需求").font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        }
    }

    private func recordBulkImport(_ count: Int) {
        guard count > 0 else { return }
        equipmentPreparationMessage = nil
        bulkImportCount = count
        WikiHaptics.selection()
        AccessibilityNotification.Announcement("已加入 \(count) 项").post()
    }

    private var emptyCartIntro: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "cart").font(CodexType.body.weight(.semibold))
                .foregroundStyle(Palette.blue)
                .frame(width: 36, height: 36)
                .background(Palette.selection, in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("清单为空").font(CodexType.title).accessibilityAddTraits(.isHeader)
                Text("可从素材详情或打造配方加入。")
                    .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    private func shoppingItemTitle(_ item: ShoppingItem) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ReferenceItemTitle(title: item.name, id: item.id).font(CodexType.body.weight(.semibold))
                if item.hunt == nil {
                    MaterialLimitBadge(item: item.id)
                    if (item.teammateCoverage?.total ?? 0) > 0 {
                        MaterialProgressBadge(item: item.id, singleLockPerColor: true)
                    } else {
                        MaterialProgressBadge(shoppingItem: item.id)
                    }
                } else if guildProgress?.locked.contains(item.id) == true {
                    CodexBadge(title: "公会任务未解锁", tone: .gold, symbol: "lock.fill", iconOnly: true)
                }
            }
            if let task = item.hunt?.taskTitle {
                Text(task).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    @ViewBuilder private var routeStatus: some View {
        if store.isCartEmpty {
            emptyCartIntro.wikiDetailCard().padding(WikiPaneStyle.detailInset)
        }
        else if pending.isEmpty { ContentUnavailableView("清单目标已全部完成", systemImage: "checkmark.circle") }
        else { ProgressView("规划路线").frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    private func showItem(_ item: ShoppingItem, compact: Bool) {
        if item.isDone(in: guildProgress) { open(Route(id: item.id)); return }
        selectedItem = item.id
        if let plan { locate(item.id, in: plan) }
        if compact { tab = .route }
        WikiHaptics.selection()
    }

    private func routeTitle(_ plan: ShoppingPlan) -> String {
        let title = switch levelPreference {
        case .high: "高等级优先"
        case .low: "低等级优先"
        case .none: prefersMonsterCount ? "怪物数量优先" : (plan.proven ? "最少地图" : "建议路线")
        }
        return "\(title) · \(plan.stops.count) 站"
    }

    private func prefersLevel(_ preference: ShoppingLevelPreference) -> Binding<Bool> {
        Binding(
            get: { levelPreference == preference },
            set: { enabled in savedLevelPreference = enabled ? preference : ShoppingLevelPreference.none }
        )
    }

    private var routeOptions: some View {
        VStack(spacing: 2) {
            Toggle("优先高等级", isOn: prefersLevel(.high))
                .accessibilityHint("规划路线时优先推荐等级更高的怪物")
            Toggle("优先低等级", isOn: prefersLevel(.low))
                .accessibilityHint("先为每种素材选最低等级的怪物，再合并同地图的目标")
            Toggle("优先怪物数量", isOn: $prefersMonsterCount)
                .accessibilityHint("优先选单场敌方总数更多的刷新点，再合并地图")
            DismantleSourceToggles(selection: $dismantleSource, repeatableOnly: $repeatableDismantleDropsOnly)
            Toggle("考虑交易度未解锁商品", isOn: $includesTradeLocked)
                .accessibilityHint("把仍需交易度解锁的商品纳入采购路线")
        }
        .font(CodexType.body)
        .tint(Palette.blue)
        .padding(.vertical, 4)
    }

    private func hasOther(_ plan: ShoppingPlan) -> Bool {
        !plan.alternatives.isEmpty || !plan.exhausted.isEmpty || !plan.eventBattles.isEmpty || !plan.missing.isEmpty
    }

    private func current(in plan: ShoppingPlan) -> Destination? {
        switch destination {
        case .purchase(let id) where plan.purchases.contains(where: { $0.id == id }): return .purchase(id)
        case .stop(let id) where plan.stops.contains(where: { $0.id == id }): return .stop(id)
        case .other where hasOther(plan): return .other
        default:
            return plan.purchases.first.map { .purchase($0.id) }
                ?? plan.stops.first.map { .stop($0.id) }
                ?? (hasOther(plan) ? .other : nil)
        }
    }

    private func installFinalPlan(_ result: ShoppingPlan) {
        plan = result
        if let id = selectedItem, pending.contains(where: { $0.id == id }) {
            locate(id, in: result)
        } else {
            selectedItem = nil
            destination = current(in: result)
        }
        let previous = highlights
        highlights = result.stops.reduce(into: [:]) { selections, stop in
            guard let saved = previous[stop.id] else { return }
            let valid = saved.intersection(stop.markers)
            if !valid.isEmpty { selections[stop.id] = valid }
        }
    }

    private func locate(_ item: String, in plan: ShoppingPlan) {
        if let purchase = plan.purchases.first(where: { $0.contains(item: item) }) {
            destination = .purchase(purchase.id)
            return
        }
        let currentStop = plan.stops.first { .stop($0.id) == destination && $0.contains(item: item) }
        if let stop = currentStop ?? plan.stops.first(where: { $0.contains(item: item) }) {
            destination = .stop(stop.id)
            highlights[stop.id] = stop.materialMarkers(item)
        } else {
            destination = .other
        }
    }

    @ViewBuilder private var detail: some View {
        if tab == .currentMap {
            if let submap {
                GeometryReader { proxy in
                    submapSources(submap, paneHeight: proxy.size.height)
                }
                .padding(WikiPaneStyle.detailInset)
                .id(submap.id)
            } else {
                currentMapStatus.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else if let plan, !pending.isEmpty {
            if case .purchase(let id) = current(in: plan),
               let purchase = plan.purchases.first(where: { $0.id == id }) {
                ScrollView {
                    purchaseCard(purchase).padding(WikiPaneStyle.detailInset)
                }
                .id(id)
            } else if case .stop(let id) = current(in: plan), let stop = plan.stops.first(where: { $0.id == id }) {
                GeometryReader { proxy in
                    station(stop, paneHeight: proxy.size.height)
                }
                .padding(WikiPaneStyle.detailInset)
                .id(id)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                        otherSources(plan)
                    }
                    .padding(WikiPaneStyle.detailInset)
                }
            }
        } else if tab == .items && showsEmptyList {
            Palette.paper.accessibilityHidden(true)
        } else { routeStatus.frame(maxWidth: .infinity, maxHeight: .infinity) }
    }

    @ViewBuilder private var currentMapSidebar: some View {
        if let region = visibleRegion, let first = region.submaps.first {
            List {
                Section(first.stop.region.isEmpty ? "子地图" : first.stop.region) {
                    ForEach(region.submaps) { map in
                        let selected = map.id == submap?.id
                        Button {
                            selectSubmap(map.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(map.title).font(CodexType.body.weight(.semibold))
                                    MaterialProgressBadge(map: map.id)
                                }
                                Text(combined(map.id == savedMap ? "存档位置" : "", "\(map.itemIDs.count) 项待办目标"))
                                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                            }
                            .wikiSidebarRow(selected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .shoppingSidebarRow()
                    }
                }
                .listSectionSeparator(.hidden)
            }
            .shoppingSidebarList()
        }
    }

    @ViewBuilder private var compactCurrentMap: some View {
        if let region = visibleRegion, let submap {
            if region.submaps.count > 1 {
                WikiChoiceDropdown(title: "子地图", selection: Binding(get: { submap.id }, set: selectSubmap),
                                   options: region.submaps.map(\.id), showsTitle: true) { id in
                    let title = region.submaps.first { $0.id == id }?.title ?? id
                    return id == savedMap ? title + " · 存档位置" : title
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, WikiPaneStyle.detailInset)
            }
            ScrollView {
                submapSources(submap)
                    .padding(.horizontal, WikiPaneStyle.detailInset)
                    .padding(.bottom, WikiPaneStyle.detailInset)
            }
            .id(submap.id)
            .wikiOuterDetailNavigation(submap.id, in: region.submaps.map(\.id), select: selectSubmap)
        } else {
            currentMapStatus.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var currentMapStatus: some View {
        if pending.isEmpty {
            ContentUnavailableView("清单里没有待获取物品", systemImage: "cart")
        } else if saveProgress == nil {
            ContentUnavailableView("暂无可用存档", systemImage: "externaldrive",
                                   description: Text("连接游戏目录或局域网存档后，可查看清单中哪些物品能在该地区获得。"))
        } else if savedMap == nil {
            ContentUnavailableView("存档位于世界地图", systemImage: "globe.asia.australia",
                                   description: Text("进入一个地区并保存游戏，即可匹配当地的清单物品。"))
        } else if visibleRegion == nil {
            ProgressView("读取当前地区")
        } else {
            ContentUnavailableView("未找到存档所在地图", systemImage: "map")
        }
    }

    private func selectSubmap(_ id: String) {
        guard id != submap?.id else { return }
        selectedSubmap = id
        currentMapHighlights = []
        WikiHaptics.selection()
    }

    private func submapSources(_ submap: ShoppingCurrentRegion.Submap, paneHeight: CGFloat? = nil) -> some View {
        let matches = pending.filter { submap.itemIDs.contains($0.id) }
        return ShoppingStopSection(stop: submap.stop, items: matches, paneHeight: paneHeight, open: open,
                                   selection: $currentMapHighlights, hasImage: submap.hasImage,
                                   mapTitle: combined(submap.stop.region == submap.stop.place ? "" : submap.stop.region, submap.title),
                                   teammateNamesByItem: latestSave?.teammateNamesByMissingItem ?? [:])
    }

    private func cycleSource(for item: String) {
        guard var updated = plan, let map = updated.cycleSource(for: item),
              let stop = updated.stops.first(where: { $0.id == map }) else { return }
        plan = updated
        selectedItem = item
        destination = .stop(map)
        highlights = highlights.filter { key, _ in updated.stops.contains { $0.id == key } }
        highlights[map] = stop.materialMarkers(item)
        WikiHaptics.selection()
    }

    private func station(_ stop: ShoppingStop, paneHeight: CGFloat? = nil) -> some View {
        let matches = pending.filter { stop.contains(item: $0.id) }
        let ordered = matches.filter { $0.id == selectedItem } + matches.filter { $0.id != selectedItem }
        return ShoppingStopSection(stop: stop, items: ordered, paneHeight: paneHeight, open: open, selection: Binding(
            get: { highlights[stop.id] ?? [] },
            set: { highlights[stop.id] = $0 }
        ), teammateNamesByItem: latestSave?.teammateNamesByMissingItem ?? [:],
           switchableItems: Set((plan?.sourceChoices ?? [:]).filter { $0.value.count > 1 }.keys),
           cycleSource: cycleSource(for:))
    }

    @ViewBuilder private var compactRoute: some View {
        if let plan, !pending.isEmpty {
            let stops = plan.purchases.map { Destination.purchase($0.id) }
                + plan.stops.map { Destination.stop($0.id) } + (hasOther(plan) ? [.other] : [])
            ScrollView {
                LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                    ForEach(plan.purchases) { purchase in
                        purchaseCard(purchase).id(Destination.purchase(purchase.id))
                    }
                    ForEach(plan.stops) { stop in
                        VStack(alignment: .leading, spacing: 12) {
                            station(stop)
                        }
                        .id(Destination.stop(stop.id))
                    }
                    if hasOther(plan) {
                        VStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) { otherSources(plan) }
                            .id(Destination.other)
                    }
                }
                .scrollTargetLayout()
                .padding(WikiPaneStyle.detailInset)
            }
            .scrollPosition(id: Binding(get: { current(in: plan) }, set: { if let id = $0 { destination = id } }),
                            anchor: .top)
            .wikiOuterDetailNavigation(current(in: plan), in: stops) { stop in
                selectedItem = nil
                destination = stop
                WikiHaptics.selection()
            }
        } else { routeStatus }
    }

    private func purchaseCard(_ purchase: ShoppingPurchaseStop) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("商店采购").font(CodexType.title).accessibilityAddTraits(.isHeader)
            Button { open(Route(id: purchase.id)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(purchase.title).font(CodexType.body.weight(.semibold))
                        if !purchase.district.isEmpty {
                            Text(purchase.district).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption)
                }
                .foregroundStyle(Palette.blue)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(purchase.lines) { line in
                Divider()
                Button { open(Route(id: line.productID)) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            ReferenceItemTitle(title: line.productName, id: line.productID, fallback: Palette.blue)
                            if line.requiresTradePoints {
                                MaterialProgressBadge(shop: purchase.id, items: [], requiresTradePoints: true)
                            }
                            Spacer(minLength: 8)
                            Text(line.targets.contains(where: \.unknown) ? "至少 ×\(line.quantity)" : "×\(line.quantity)")
                                .font(CodexType.number).foregroundStyle(Palette.secondaryInk)
                        }
                        if let cost = line.cost {
                            Text(line.dismantles ? "购买加拆解约 \(cost.formatted()) 金" : "约 \(cost.formatted()) 金")
                                .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                        }
                        if !line.tradeCondition.isEmpty {
                            Text(line.tradeCondition).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                        }
                    }
                    .font(CodexType.body)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if line.dismantles {
                    ForEach(line.targets) { item in
                        Button { open(Route(id: item.id)) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "scissors")
                                ReferenceItemTitle(title: item.name, id: item.id, fallback: Palette.blue)
                                Spacer(minLength: 8)
                                Text(item.amount).font(CodexType.number).foregroundStyle(Palette.secondaryInk)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 8)
                    }
                }
            }
        }
        .wikiDetailCard()
    }

    @ViewBuilder private func otherSources(_ plan: ShoppingPlan) -> some View {
        let filter = selectedItem.flatMap { id in plan.stops.contains { $0.contains(item: id) } ? nil : id }
        if plan.alternatives.contains(where: { filter == nil || filter == $0.item }) {
            let groups = Dictionary(grouping: plan.alternatives, by: \.item)
            VStack(alignment: .leading, spacing: 8) {
                Text("其他获取途径").font(CodexType.title).accessibilityAddTraits(.isHeader)
                ForEach(pending.filter { groups[$0.id] != nil && (filter == nil || filter == $0.id) }) { item in
                    if plan.stops.isEmpty || filter != nil {
                        shoppingItemTitle(item)
                        alternativeLinks(groups[item.id, default: []])
                    } else {
                        DisclosureGroup {
                            alternativeLinks(groups[item.id, default: []])
                        } label: {
                            shoppingItemTitle(item)
                        }
                    }
                }
            }
            .wikiDetailCard()
        }
        unavailableItems("一次性来源已击杀", items: plan.exhausted.filter { filter == nil || $0.id == filter })
        unavailableItems("事件战斗已从路线排除", items: plan.eventBattles.filter { filter == nil || $0.id == filter })
        let missingTitle = dismantleSource == .monsters && repeatableDismantleDropsOnly
            ? "没有符合筛选条件的获取来源" : "获取来源未收录"
        unavailableItems(missingTitle, items: plan.missing.filter { filter == nil || $0.id == filter })
    }

    @ViewBuilder private func unavailableItems(_ title: String, items: [ShoppingItem]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(CodexType.title).accessibilityAddTraits(.isHeader)
                ForEach(items) { item in
                    Button { open(Route(id: item.id)) } label: {
                        shoppingItemTitle(item)
                    }
                }
            }
            .wikiDetailCard()
        }
    }

    private func alternativeLinks(_ alternatives: [ShoppingAlternative]) -> some View {
        ForEach(alternatives, id: \.self) { row in
            Button {
                if row.quest { openQuest(row.target) } else { open(Route(id: row.target)) }
            } label: {
                VStack(alignment: .leading) {
                    HStack(spacing: 6) {
                        ReferenceItemTitle(title: row.title, id: row.target, fallback: Palette.blue)
                        if let items = row.shopItems {
                            MaterialProgressBadge(shop: row.target, items: items, requiresTradePoints: items.isEmpty)
                        }
                        if row.mapLocked { MaterialProgressBadge(reasons: [.map]) }
                        MaterialProgressBadge(dropBooks: row.drops)
                    }
                    Text(row.note).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
            }
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder private func itemSection(_ title: String, items: [ShoppingItem], compact: Bool,
                                          equipmentPreparation: Bool = false) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(items) { item in
                    let automaticKills = item.kills(in: guildProgress)
                    let done = item.isDone(in: guildProgress)
                    HStack {
                        Button {
                            if equipmentPreparation { store.toggleEquipmentPreparation(item.id) }
                            else { store.toggle(item.id) }
                            WikiHaptics.selection()
                        } label: {
                            Image(systemName: done ? "checkmark.circle.fill" : "circle").frame(width: 32, height: 36)
                        }
                        .disabled(automaticKills == item.quantity || (item.hunt?.taskTitle != nil && automaticKills != nil))
                        .accessibilityLabel(done ? "恢复待取得" : "标记完成")
                        Button {
                            showItem(item, compact: compact)
                        } label: {
                            shoppingItemTitle(item)
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        Spacer()
                        let count = item.hunt == nil ? item.amount : (done ? "\(item.quantity)/\(item.quantity)"
                            : automaticKills.map { "\($0)/\(item.quantity) · 差 \(item.quantity - $0)" } ?? "目标 \(item.quantity) 只")
                        if equipmentPreparation || item.hunt?.taskTitle != nil {
                            Text(count).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                        } else {
                            Button(count) { quantity = item.quantity > 0 ? String(item.quantity) : ""; edit = item }
                                .font(CodexType.small)
                                .accessibilityHint(item.hunt == nil ? "修改目标数量" : "修改目标击杀数")
                        }
                    }
                    .buttonStyle(.borderless)
                    .wikiSidebarRow(selected: selectedItem == item.id)
                    .shoppingSidebarRow()
                    .accessibilityAddTraits(selectedItem == item.id ? .isSelected : [])
                    .contextMenu { Button(item.hunt == nil ? "素材详情" : "讨伐目标详情") { open(Route(id: item.id)) } }
                    .swipeActions {
                        Button("移除", role: .destructive) {
                            if equipmentPreparation { store.removeEquipmentPreparation(item.id) }
                            else { store.remove(item.id) }
                        }
                    }
                }
            }
            .listSectionSeparator(.hidden)
        }
    }
}

private struct ShoppingTeammatePicker: View {
    let save: TeammateSave
    let add: ([TeammateMaterialNeed]) -> Void
    private let names: [String: String]
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<Int>
    @State private var expandedTeammates: Set<Int> = []

    init(save: TeammateSave, add: @escaping ([TeammateMaterialNeed]) -> Void) {
        self.save = save
        self.add = add
        names = TeammateMaterialNeed.itemNames(for: Set(save.teammates.flatMap(\.needs).map(\.id)))
        _selected = State(initialValue: Set(save.squads.joined().map(\.id)))
    }

    var body: some View {
        let squads = save.squads
        let squadIDs = Set(squads.joined().map(\.id))
        let selection = save.teammates.filter { selected.contains($0.id) }
        let squadsSelected = squadIDs.isSubset(of: selected)
        NavigationStack {
            List {
                if !squadIDs.isEmpty {
                    Button(squadsSelected ? "取消全选上场队友" : "全选上场队友") {
                        if squadsSelected { selected.subtract(squadIDs) }
                        else { selected.formUnion(squadIDs) }
                    }
                }
                ForEach(squads.indices, id: \.self) { index in
                    teamSection(TeammateSave.squadTitles[index], teammates: squads[index])
                }
                teamSection("板凳队友", teammates: save.reserves)
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 44)
            .navigationTitle("选择队友")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入购物车") {
                        add(TeammateMaterialNeed.missing(for: selection, names: names))
                        dismiss()
                    }
                    .disabled(!selection.contains { $0.needs.contains { $0.missing > 0 } })
                    .accessibilityIdentifier("cart-confirm-teammate-needs")
                }
            }
        }
    }

    @ViewBuilder private func teamSection(_ title: String, teammates: [TeammateSave.Teammate]) -> some View {
        if !teammates.isEmpty {
            Section(title) {
                ForEach(teammates) { teammate in
                    VStack(alignment: .leading, spacing: 0) {
                        teammateRow(teammate)
                        if expandedTeammates.contains(teammate.id) {
                            needPreview(teammate.needs)
                                .padding(.leading, 44)
                                .padding(.bottom, 4)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                }
            }
        }
    }

    private func teammateRow(_ teammate: TeammateSave.Teammate) -> some View {
        let checked = selected.contains(teammate.id)
        let expanded = expandedTeammates.contains(teammate.id)
        let missing = teammate.needs.filter { $0.missing > 0 }
        return HStack(spacing: 0) {
            Button {
                if checked { selected.remove(teammate.id) }
                else { selected.insert(teammate.id) }
            } label: {
                HStack(spacing: 8) {
                    CharacterPortrait(entryID: CharacterPortrait.guideID(named: teammate.name), size: 36,
                                      teammateID: teammate.characterID)
                    Text(teammate.name)
                    if !missing.isEmpty {
                        MaterialProgressBadge(materials: missing.map(\.id), singleLockPerColor: true)
                    }
                    Spacer(minLength: 8)
                    Text(missing.isEmpty ? "已齐" : "缺 \(missing.count) 种")
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(Palette.blue)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(checked ? .isSelected : [])
            if !teammate.needs.isEmpty {
                Button {
                    if expanded { expandedTeammates.remove(teammate.id) }
                    else { expandedTeammates.insert(teammate.id) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(CodexType.small.weight(.semibold))
                        .foregroundStyle(Palette.blue)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "收起\(teammate.name)的需求" : "预览\(teammate.name)的需求")
                .accessibilityIdentifier("cart-teammate-preview-\(teammate.id)")
            }
        }
    }

    private func needPreview(_ needs: [TeammateSave.Need]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(needs) { need in
                Divider()
                HStack(spacing: 6) {
                    ReferenceItemTitle(title: names[need.id] ?? "未收录道具", id: need.id, fallback: Palette.blue)
                    MaterialLimitBadge(item: need.id)
                    MaterialProgressBadge(item: need.id, singleLockPerColor: true)
                    Spacer(minLength: 4)
                    CodexBadge(title: "\(need.held)/\(need.target)", tone: need.missing == 0 ? .teal : .gold,
                               symbol: need.missing == 0 ? "checkmark" : nil)
                        .monospacedDigit()
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("持有 \(need.held)，需求 \(need.target)")
                }
                .font(CodexType.small)
                .padding(.vertical, 6)
            }
        }
    }
}

private extension View {
    func shoppingSidebarList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Palette.sidebar)
    }

    func shoppingSidebarRow() -> some View {
        listRowInsets(EdgeInsets(top: WikiPaneStyle.sidebarSpacing / 2, leading: WikiPaneStyle.sidebarInset,
                                bottom: WikiPaneStyle.sidebarSpacing / 2, trailing: WikiPaneStyle.sidebarInset))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

private struct ShoppingStopSection: View {
    private struct SourceRow: Identifiable {
        let activity: ShoppingActivity
        let detail: ShoppingActivity.Detail
        var id: [[String]] { [activity.id, detail.id] }
    }

    let stop: ShoppingStop
    let items: [ShoppingItem]
    let paneHeight: CGFloat?
    let open: (Route) -> Void
    @Binding var selection: Set<String>
    var hasImage = true
    var mapTitle: String? = nil
    var teammateNamesByItem: [String: [String]] = [:]
    var switchableItems: Set<String> = []
    var cycleSource: ((String) -> Void)?
    @Environment(\.sendShoppingTracking) private var sendShoppingTracking
    @State private var pulse: Date?

    private func focus(_ markers: Set<String>) {
        selection = selection == markers ? [] : markers
    }

    var body: some View {
        if let height = paneHeight {
            VStack(spacing: 8) {
                // Keep the map visible even when the source list is long.
                ViewThatFits(in: .vertical) {
                    mapCard(limit: height * 0.32)
                    ScrollView { mapCard(limit: height * 0.24) }
                }
                .frame(maxHeight: height * 0.58, alignment: .top)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) { materials }
                        .padding(.bottom, 8)
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 8, pinnedViews: [.sectionHeaders]) {
                Section {
                    materials
                } header: {
                    mapCard(limit: 200)
                        .background(Palette.paper)
                }
            }
        }
    }

    private func mapCard(limit: CGFloat?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(mapTitle ?? stop.displayPlace).font(CodexType.title)
                MaterialProgressBadge(map: stop.id)
                Spacer(minLength: 6)
                if !items.isEmpty, let sendShoppingTracking {
                    GameTrackingButton(title: "同步到游戏", accessibilityTitle: "把本站素材和怪物同步到游戏追踪",
                                       identifier: "sync-shopping-stop-to-game") {
                        let ids = Set(items.map(\.id))
                        var configurations: [Int: Set<String>] = [:]
                        for detail in stop.activities.flatMap(\.details) where ids.contains(detail.item) {
                            for configuration in detail.monsterConfigurations {
                                configurations[configuration, default: []].insert(detail.item)
                            }
                        }
                        return try await sendShoppingTracking.perform(items, configurations)
                    }
                    .id(stop.id)
                }
            }
            if hasImage && !items.isEmpty {
                AtlasMap(code: stop.id, filter: stop.markers, highlighted: selection.intersection(stop.markers),
                         highlightPulse: pulse, heightLimit: limit, showsPointPicker: true,
                         encounterConfigurations: stop.monsterConfigurationsByMarker,
                         selection: Binding(get: { selection.count == 1 ? selection.first ?? "" : "" },
                                            set: { focus([$0]) }))
            }
        }
        .wikiDetailCard()
        .onChange(of: selection, initial: true) { _, markers in
            pulse = markers.isEmpty ? nil : .now
        }
    }

    @ViewBuilder private var materials: some View {
        let sources = Dictionary(grouping: stop.activities.flatMap { activity in
            activity.details.map { SourceRow(activity: activity, detail: $0) }
        }, by: { $0.detail.item })
        if items.isEmpty {
            Text("该子地图没有匹配的采集或讨伐目标")
                .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                .frame(maxWidth: .infinity, alignment: .leading)
                .wikiDetailCard()
        }
        ForEach(items) { item in
            VStack(alignment: .leading, spacing: 6) {
                materialHeader(item)
                ForEach(sources[item.id, default: []]) { source in
                    sourceRow(source.activity, detail: source.detail)
                }
            }
            .wikiDetailCard()
        }
    }

    @ViewBuilder private func materialHeader(_ item: ShoppingItem) -> some View {
        let title = HStack(alignment: .firstTextBaseline, spacing: 6) {
            ReferenceItemTitle(title: item.name, id: item.id)
            MaterialLimitBadge(item: item.id)
            MaterialProgressBadge(shoppingItem: item.id, drops: stop.monsterDrops(for: item.id))
            Text(item.amount)
        }
        .font(CodexType.body.weight(.semibold))
        VStack(alignment: .leading, spacing: 3) {
            if switchableItems.contains(item.id), let cycleSource {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        title
                        Spacer(minLength: 6)
                        sourceButton { cycleSource(item.id) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        title
                        sourceButton { cycleSource(item.id) }
                    }
                }
            } else {
                title
            }
            if let names = teammateNamesByItem[item.id], !names.isEmpty {
                Text("队友需求 · \(names.joined(separator: "、"))")
                    .font(CodexType.label)
                    .foregroundStyle(Palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func sourceButton(_ action: @escaping () -> Void) -> some View {
        Button("切换来源", systemImage: "arrow.clockwise", action: action)
            .font(CodexType.small)
            .buttonStyle(.bordered)
            .fixedSize(horizontal: true, vertical: false)
    }

    private func sourceRow(_ activity: ShoppingActivity, detail: ShoppingActivity.Detail) -> some View {
        let selected = !selection.isDisjoint(with: detail.markers)
        let heading = HStack(spacing: 5) {
            Text(activity.title)
            if detail.target.isEmpty {
                MaterialProgressBadge(source: detail.item, map: stop.id, markers: detail.markers)
            } else if detail.target.hasPrefix("monster:") {
                let marks = Catalog.monsterMarks(for: [detail.target])
                let placementMarks = detail.onceOnly ? marks.union(.onceOnly) : marks.subtracting(.onceOnly)
                MonsterMarkBadges(marks: activity.id.first == "掉落装备后拆解" ? placementMarks : marks)
                MaterialProgressBadge(dropBooks: detail.drops)
            }
        }
            .font(CodexType.small)
            .foregroundStyle(selected ? Palette.blue : Palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        let note = combined(detail.tier, detail.note)
        let gathering = detail.target.isEmpty
        let route = Route(id: gathering ? "map:" + stop.id : detail.target, point: detail.focusMarker)

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if detail.markers.isEmpty {
                    heading
                } else {
                    Button {
                        WikiHaptics.selection()
                        focus(detail.markers)
                    } label: { heading.frame(minHeight: 28, alignment: .leading).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityHint("在本图高亮对应位置")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if !note.isEmpty {
                    Text(QuestReferences.text(note)).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                WikiHaptics.selection()
                open(route)
            } label: {
                Image(systemName: "chevron.right")
                    .font(CodexType.small.weight(.semibold))
                    .foregroundStyle(Palette.blue)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(gathering ? "查看\(stop.displayPlace)地图详情" : "查看\(activity.title)详情")
        }
    }
}
