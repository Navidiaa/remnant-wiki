import SwiftUI
import UniformTypeIdentifiers


struct TeammateNeedsPage<Detail: View>: View {
    enum Mode: Equatable {
        case needs, skills, units, party

        var title: String {
            switch self {
            case .needs: "队友需求"
            case .skills: "技能学习"
            case .party: "队伍编辑"
            case .units: "我的队友"
            }
        }
    }

    let catalog: Catalog
    let mode: Mode
    let close: () -> Void
    let usesLANSaves: Bool
    let lanSaves: [TeammateSave]?
    let lanStatus: String?
    let openLANSettings: () -> Void
    let refreshLAN: () -> Void
    let useLocalSaves: () -> Void
    @ViewBuilder let itemDetail: (Route, @escaping (Route) -> Void) -> Detail

    @Environment(ShoppingStore.self) private var shopping
    @Environment(\.openShoppingPage) private var openShopping
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage(TeammateSave.folderBookmarkKey) private var folderBookmark = Data()
    @State private var choosingFolder = false
    @State private var saves: [TeammateSave] = []
    @State private var unreadable = 0
    @State private var chosenSlot: Int?
    @State private var names: [String: String] = [:]
    @State private var loading = false
    @State private var loadError: String?
    @State private var revision = 0
    @State private var lastAddition: AdditionFeedback?
    @State private var selectedTeammateID: Int?
    @State private var showsCompactDetail = false
    @State private var detailPath: [Route] = []
    @State private var rosterFilter = RosterFilter.all
    @State private var unitSearch = ""
    @State private var unitSection = UnitSection.overview

    private enum RosterFilter: String, CaseIterable {
        case all = "全部", active = "出战", reserves = "候补"
    }

    private enum UnitSection: String, CaseIterable {
        case overview = "属性与装备", skills = "技能与职业", materials = "素材需求", introduction = "介绍"
    }

    private struct LoadRequest: Equatable {
        let bookmark: Data
        let phase: ScenePhase
        let revision: Int
        let remote: Bool
        let remoteSnapshot: UUID?
        let remoteStatus: String?
    }

    private struct AdditionFeedback {
        let count: Int
        let teammateID: Int?
    }

    private var current: TeammateSave? {
        chosenSlot.flatMap { slot in saves.first { $0.id == slot } } ?? saves.first
    }

    var body: some View {
        NavigationStack(path: $detailPath) {
            Group {
                if let current, loadError == nil {
                    if mode == .party {
                        PartyEditor(save: current, remote: usesLANSaves, localBookmark: folderBookmark, onSaved: {
                            if usesLANSaves { refreshLAN() } else { revision += 1 }
                        }) { saveControls(current, materials: []) }
                    } else { needsWorkspace(current) }
                } else if loading {
                    ProgressView("读取游戏存档")
                } else {
                    ContentUnavailableView {
                        Label("选择游戏文件夹", systemImage: "folder")
                    } description: {
                        Text(loadError ?? "选择 iPhone 上的游戏文件夹，或连接同一网络中的 Mac。")
                    } actions: {
                        Button("选择文件夹") { choosingFolder = true }
                        Button("Mac 局域网存档", action: openLANSettings)
                    }
                }
            }
            .navigationTitle(mode.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Route.self) { route in
                itemDetail(route, openDetail)
                    .environment(\.materialSaveProgress, current?.progress)
                    .environment(\.latestAccessoryRequestMembers, current?.progress.accessoryRequestMembers ?? [])
                    .navigationBarTitleDisplayMode(.inline)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", systemImage: "chevron.backward", action: close)
                }
                if mode == .needs || mode == .units { ShoppingShortcut() }
                ToolbarItem(placement: .primaryAction) {
                    WikiDropdown(title: "存档选项") {
                        Label("存档选项", systemImage: "ellipsis.circle")
                    } rows: { select in
                        WikiDropdownRow(title: "重新读取", icon: "arrow.clockwise") {
                            select { if usesLANSaves { refreshLAN() } else { revision += 1 } }
                        }
                        .disabled(!usesLANSaves && (folderBookmark.isEmpty || loading))
                        WikiDropdownRow(title: "Mac 局域网存档", icon: "desktopcomputer") { select(openLANSettings) }
                        WikiDropdownRow(title: "选择存档文件夹", icon: "folder") { select { choosingFolder = true } }
                    }
                }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                do {
                    let bookmark = try GameMaterialTracking.bookmark(for: result.get())
                    chosenSlot = nil
                    folderBookmark = bookmark
                    useLocalSaves()
                    revision += 1
                } catch {
                    if (error as NSError).code != NSUserCancelledError {
                        loadError = "无法访问这个文件夹，请重新选择。"
                    }
                }
            }
            .task(id: LoadRequest(bookmark: folderBookmark, phase: scenePhase, revision: revision,
                                  remote: usesLANSaves, remoteSnapshot: lanSaves?.first?.progress.snapshotID,
                                  remoteStatus: lanSaves == nil ? lanStatus : nil)) {
                await refresh()
            }
            .onChange(of: usesLANSaves) { _, _ in
                chosenSlot = nil
            }
            .onChange(of: chosenSlot) { _, _ in
                lastAddition = nil
                selectedTeammateID = nil
                showsCompactDetail = false
            }
        }
    }

    private func openDetail(_ route: Route) {
        guard detailPath.last != route else { return }
        detailPath.append(route)
    }

    private func itemName(_ need: TeammateSave.Need) -> String {
        names[need.id] ?? "未收录道具"
    }

    private func needsWorkspace(_ save: TeammateSave) -> some View {
        let (squads, reserves) = rosterGroups(save)
        let teammates = squads.flatMap { $0 } + reserves
        let materials = mode == .needs ? TeammateMaterialNeed.missing(for: teammates, names: names) : []
        let selected = teammates.first { $0.id == selectedTeammateID } ?? teammates.first
        return WorkspaceLayout { proxy, regular in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let fold = proxy.wikiActiveFoldFrame
            if let fold, !fold.isNull, fold.height > fold.width,
               fold.minX > 0, fold.maxX < bounds.width {
                HStack(spacing: 0) {
                    roster(save, materials: materials, selected: selected?.id)
                        .frame(width: fold.minX)
                    Color.clear.frame(width: fold.width).accessibilityHidden(true)
                    needsDetail(selected, save: save)
                        .frame(width: bounds.width - fold.maxX)
                }
            } else if let fold, !fold.isNull, fold.width > fold.height,
                      fold.minY > 0, fold.maxY < bounds.height {
                VStack(spacing: 0) {
                    needsDetail(selected, save: save)
                        .padding(.bottom, WikiPaneStyle.foldSpacing)
                        .frame(height: fold.minY)
                    Color.clear.frame(height: fold.height).accessibilityHidden(true)
                    roster(save, materials: materials, selected: selected?.id)
                        .padding(.top, WikiPaneStyle.foldSpacing)
                        .frame(height: bounds.height - fold.maxY)
                }
            } else if regular && bounds.width >= 550 {
                HStack(spacing: 0) {
                    roster(save, materials: materials, selected: selected?.id)
                        .frame(width: min(bounds.width * 0.46, max(235, bounds.width * 0.38)))
                    Divider()
                    needsDetail(selected, save: save)
                }
            } else if showsCompactDetail, let selected {
                needsDetail(selected, save: save, compact: true)
                    .wikiOuterDetailNavigation(selected.id, in: teammates.map(\.id), select: selectTeammate)
            } else {
                roster(save, materials: materials, selected: nil)
            }
        }
        .environment(\.materialSaveProgress, save.progress)
    }

    private func rosterGroups(_ save: TeammateSave) -> ([[TeammateSave.Teammate]], [TeammateSave.Teammate]) {
        if mode == .needs { return (save.squads, save.reserves) }
        guard mode == .units else { return (save.skillSquads, save.skillReserves) }
        let query = unitSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ member: TeammateSave.Teammate) -> Bool {
            query.isEmpty || member.name.localizedStandardContains(query)
                || (CareerProgress.currentJob(id: member.skills.careerID)?.name.localizedStandardContains(query) == true)
        }
        let squads = save.skillSquads.map { rosterFilter == .reserves ? [] : $0.filter(matches) }
        let reserves = rosterFilter == .active ? [] : save.skillReserves.filter(matches)
        return (squads, reserves)
    }

    private func roster(_ save: TeammateSave, materials: [TeammateMaterialNeed], selected: Int?) -> some View {
        let (squads, reserves) = rosterGroups(save)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: WikiPaneStyle.sidebarSpacing) {
                saveControls(save, materials: materials)
                if mode == .units { unitRosterControls }
                if squads.allSatisfy(\.isEmpty), reserves.isEmpty {
                    Text(mode == .units && (rosterFilter != .all || !unitSearch.isEmpty)
                         ? "没有符合条件的队友" : "这个存档还没有队友")
                        .foregroundStyle(Palette.secondaryInk)
                        .padding(.top, 4)
                }
                ForEach(squads.indices, id: \.self) { index in
                    rosterSection(TeammateSave.squadTitles[index], teammates: squads[index], selected: selected)
                }
                rosterSection("板凳队友", teammates: reserves, selected: selected)
            }
            .padding(WikiPaneStyle.sidebarInset)
        }
        .background(Palette.sidebar)
    }

    @ViewBuilder private func rosterSection(_ title: String, teammates: [TeammateSave.Teammate],
                                            selected: Int?) -> some View {
        if !teammates.isEmpty {
            Section {
                ForEach(teammates) { teammate in
                    rosterRow(teammate, selected: teammate.id == selected)
                }
            } header: {
                Text(title)
                    .font(CodexType.title)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
            }
        }
    }

    private func rosterRow(_ teammate: TeammateSave.Teammate, selected: Bool) -> some View {
        let missing = mode == .needs ? teammate.needs.filter { $0.missing > 0 } : []
        let caption = switch mode {
        case .needs: missing.isEmpty ? "暂无缺口" : "缺 \(missing.count) 种道具"
        case .skills: "已学 \(teammate.skills.arts.count) 招"
        case .party, .units: CareerProgress.currentJob(id: teammate.skills.careerID)?.name ?? "职业待确认"
        }
        return Button {
            selectTeammate(teammate.id)
        } label: {
            HStack(spacing: 8) {
                CharacterPortrait(entryID: CharacterPortrait.guideID(named: teammate.name), size: 36,
                                  teammateID: teammate.characterID)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(teammate.name).font(CodexType.body.weight(.semibold))
                        if !missing.isEmpty {
                            MaterialProgressBadge(materials: missing.map(\.id), singleLockPerColor: true)
                        }
                    }
                    Text(caption)
                        .font(CodexType.label)
                        .foregroundStyle(Palette.secondaryInk)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(CodexType.small)
                    .foregroundStyle(Palette.secondaryInk)
                    .accessibilityHidden(true)
            }
            .wikiSidebarRow(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("teammate-row-\(teammate.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selectTeammate(_ id: Int) {
        selectedTeammateID = id
        showsCompactDetail = true
        WikiHaptics.selection()
    }

    private func saveControls(_ save: TeammateSave, materials: [TeammateMaterialNeed]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WikiChoiceDropdown(title: "存档", selection: $chosenSlot,
                               options: [nil] + saves.map { Optional($0.id) }, showsTitle: true) { id in
                guard let slot = saves.first(where: { $0.id == id }) else { return "自动选最新" }
                return "\(slot.label) · \(slot.date.formatted(date: .abbreviated, time: .shortened))"
            }
            LabeledContent(save.label, value: save.date.formatted(date: .abbreviated, time: .shortened))
                .foregroundStyle(Palette.secondaryInk)
            if mode == .needs {
                Button("把全部缺口加入素材清单", systemImage: "cart.badge.plus") {
                    addToShopping(materials, save: save)
                }
                .disabled(materials.isEmpty || loading)
                if let lastAddition {
                    Button("查看素材清单", systemImage: "cart") { openShopping() }
                    if lastAddition.teammateID == nil {
                        Text("已加入 \(lastAddition.count) 种道具").foregroundStyle(Palette.secondaryInk)
                    }
                }
            }
            if unreadable > 0 {
                Text("另有 \(unreadable) 个存档无法读取").foregroundStyle(Palette.secondaryInk)
            }
        }
        .font(CodexType.small)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .wikiSidebarCard()
    }

    @ViewBuilder private func needsDetail(_ teammate: TeammateSave.Teammate?, save: TeammateSave, compact: Bool = false) -> some View {
        if let teammate {
            ScrollView {
                VStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                    if compact {
                        Button("队友列表", systemImage: "chevron.backward") { showsCompactDetail = false }
                    }
                    switch mode {
                    case .party, .units:
                        unitHeader(teammate, save: save)
                        if typeSize.isAccessibilitySize {
                            WikiChoiceDropdown(title: "队友详情", selection: $unitSection,
                                               options: UnitSection.allCases, name: \.rawValue)
                        } else {
                            unitSectionPicker.pickerStyle(.segmented)
                        }
                        switch unitSection {
                        case .introduction:
                            if let character = catalog.character(for: CharacterPortrait.guideID(named: teammate.name)) {
                                RouteRankCard(name: character.title, rank: save.guildTasks?.battleRank)
                                ForEach(character.sections) { section in
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text(section.title).font(CodexType.title).accessibilityAddTraits(.isHeader)
                                        CharacterProfileFields(section: section, catalog: catalog, open: openDetail)
                                    }.wikiDetailCard()
                                }
                            } else {
                                Text("42 人介绍暂未收录这位队友。").foregroundStyle(Palette.secondaryInk).wikiDetailCard()
                            }
                        case .overview:
                            unitOverview(teammate, progress: save.progress)
                        case .skills:
                            SkillLearningDetail(snapshot: save.progress.snapshotID, member: teammate.id, progress: teammate.skills)
                        case .materials:
                            materialNeeds(teammate, save: save, compact: compact)
                        }
                    case .skills:
                        Text(teammate.name).font(CodexType.display).accessibilityAddTraits(.isHeader)
                        SkillLearningDetail(snapshot: save.progress.snapshotID, member: teammate.id, progress: teammate.skills)
                    case .needs:
                        Text(teammate.name).font(CodexType.display).accessibilityAddTraits(.isHeader)
                        materialNeeds(teammate, save: save, compact: compact)
                    }
                }
                .padding(WikiPaneStyle.detailInset)
                .frame(maxWidth: 840, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .id(mode == .units ? teammate.id : nil)
            .background(Palette.paper)
        } else {
            ContentUnavailableView(mode == .units && (rosterFilter != .all || !unitSearch.isEmpty)
                                   ? "没有符合条件的队友" : "这个存档还没有队友",
                                   systemImage: "person.2")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.paper)
        }
    }

    private var unitRosterControls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").accessibilityHidden(true)
                TextField("搜索队友或职业", text: $unitSearch)
                    .font(CodexType.body)
                    .foregroundStyle(Palette.ink)
                    .accessibilityIdentifier("unit-roster-search")
            }
            .foregroundStyle(Palette.secondaryInk)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .wikiSidebarCard()
            Picker("队友范围", selection: $rosterFilter) {
                ForEach(RosterFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var unitSectionPicker: some View {
        Picker("队友详情", selection: $unitSection) {
            ForEach(UnitSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    private func unitHeader(_ teammate: TeammateSave.Teammate, save: TeammateSave) -> some View {
        let squad = save.skillSquads.firstIndex { $0.contains { $0.id == teammate.id } }
        let placement = squad.map { index in
            TeammateSave.squadTitles[index] + (save.skillSquads[index].first?.id == teammate.id ? " · 队长" : "")
        } ?? "候补队友"
        return HStack(alignment: .center, spacing: 12) {
            CharacterPortrait(entryID: CharacterPortrait.guideID(named: teammate.name),
                              size: 56, teammateID: teammate.characterID)
            VStack(alignment: .leading, spacing: 4) {
                Text(teammate.name).font(CodexType.display).accessibilityAddTraits(.isHeader)
                if let job = CareerProgress.currentJob(id: teammate.skills.careerID) {
                    Text(job.name).font(CodexType.body.weight(.semibold)).foregroundStyle(Palette.blue)
                }
                Text(placement).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
        }
        .wikiDetailCard()
    }

    @ViewBuilder private func unitOverview(_ teammate: TeammateSave.Teammate, progress: MaterialSaveProgress) -> some View {
        let details = teammate.details
        VStack(alignment: .leading, spacing: 10) {
            Text("存档属性").font(CodexType.title).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 130 : 68),
                                         spacing: 6, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(details.attributes) { attribute in
                    CodexMetric(title: attribute.id, value: attribute.value.formatted(),
                                accent: attribute.id == "HP" || attribute.id == "AP")
                }
            }
            DisclosureGroup("属性成长") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(details.attributes) { attribute in
                        LabeledContent(attribute.id) {
                            Text("基础 \(attribute.base) · Lv.\(attribute.level) · 经验 \(attribute.experience.formatted())")
                                .monospacedDigit()
                        }
                    }
                }
                .font(CodexType.small)
                .padding(.top, 8)
            }
            .font(CodexType.body)
        }
        .wikiDetailCard()

        VStack(alignment: .leading, spacing: 8) {
            Text("当前装备").font(CodexType.title).accessibilityAddTraits(.isHeader)
            if let focus = [1: "均衡", 2: "武技", 3: "术法"][teammate.skills.equipmentFocus] {
                LabeledContent("培养方针", value: focus).font(CodexType.small)
            }
            ForEach(details.equipment.filter { $0.itemID != nil || $0.upgradeID != nil || !$0.materials.isEmpty }) { equipment in
                Divider()
                equipmentRow(equipment)
            }
        }
        .wikiDetailCard()
        if teammate.id != 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("可能索要饰品").font(CodexType.title).accessibilityAddTraits(.isHeader)
                if let requests = AccessoryRequests.requests(unitID: teammate.id, progress: progress) {
                    if requests.isEmpty {
                        Text("暂无符合条件的饰品").font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    } else {
                        Text("包含尚未持有的饰品，实际索要以游戏为准。")
                            .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                        ForEach(requests) { request in
                            Divider()
                            NavigationLink(value: Route(id: request.id)) {
                                HStack(spacing: 5) {
                                    ReferenceItemTitle(title: "\(request.name) (\(request.rank))",
                                                       id: request.id, fallback: Palette.blue)
                                        .layoutPriority(1)
                                    EquipmentLimitBadge(id: request.id)
                                    if request.stored > 0 {
                                        Text("×\(request.stored)")
                                            .font(CodexType.label)
                                            .foregroundStyle(Palette.green)
                                            .accessibilityLabel("仓库 \(request.stored) 件")
                                    }
                                    Spacer(minLength: 2)
                                    if !request.effects.isEmpty {
                                        Text(request.effects)
                                            .font(CodexType.small)
                                            .foregroundStyle(Palette.secondaryInk)
                                    }
                                    Image(systemName: "chevron.right").font(CodexType.label)
                                        .foregroundStyle(Palette.blue).accessibilityHidden(true)
                                }
                                .font(CodexType.body)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } else {
                    Text("暂无索要资料").font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
            }
            .wikiDetailCard()
        }
        VStack(alignment: .leading, spacing: 8) {
            Text("战斗统计").font(CodexType.title).accessibilityAddTraits(.isHeader)
            LabeledContent("物理攻击次数", value: details.physicalAttacks.formatted())
            LabeledContent("术法攻击次数", value: details.mysticAttacks.formatted())
        }
        .font(CodexType.body)
        .wikiDetailCard()
    }

    private func equipmentRow(_ equipment: TeammateSave.UnitDetails.Equipment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(equipment.id).font(CodexType.label.weight(.semibold)).foregroundStyle(Palette.secondaryInk)
            if let current = equipment.itemID { equipmentLink(current) }
            if let upgrade = equipment.upgradeID {
                if typeSize.isAccessibilitySize {
                    upgradeLabel
                    equipmentLink(upgrade)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        upgradeLabel
                        equipmentLink(upgrade)
                    }
                }
            }
            ForEach(equipment.materials) { need in
                HStack(spacing: 6) {
                    needTitle(need)
                    Text("缺 \(need.missing)").font(CodexType.label).monospacedDigit()
                        .foregroundStyle(Palette.secondaryInk)
                }
            }
        }
    }

    private var upgradeLabel: some View {
        Label("下一件", systemImage: "arrow.turn.down.right")
            .font(CodexType.label).foregroundStyle(Palette.teal)
    }

    @ViewBuilder private func equipmentLink(_ itemID: UInt32) -> some View {
        let id = "item:\(itemID)"
        if let name = names[id] {
            NavigationLink(value: Route(id: id)) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    ReferenceItemTitle(title: name, id: id, fallback: Palette.blue)
                    Image(systemName: "chevron.right").font(CodexType.label)
                        .foregroundStyle(Palette.blue).accessibilityHidden(true)
                }
                .font(CodexType.body)
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
        } else {
            Text("未收录装备").font(CodexType.body).foregroundStyle(Palette.secondaryInk)
        }
    }

    private func materialNeeds(_ teammate: TeammateSave.Teammate, save: TeammateSave, compact: Bool) -> some View {
        let materials = TeammateMaterialNeed.missing(for: [teammate], names: names)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("道具需求").font(CodexType.title).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if !materials.isEmpty {
                    Button("添加此队友全部", systemImage: "cart.badge.plus") {
                        addToShopping(materials, save: save, teammateID: teammate.id)
                    }
                    .font(CodexType.small)
                    .frame(minHeight: 44)
                    .disabled(loading)
                }
            }
            if let lastAddition, lastAddition.teammateID == teammate.id {
                Text("已加入 \(lastAddition.count) 种道具")
                    .font(CodexType.small)
                    .foregroundStyle(Palette.secondaryInk)
                if compact {
                    Button("查看素材清单", systemImage: "cart") { openShopping() }
                }
            }
            if teammate.needs.isEmpty {
                Text("本轮无道具需求").foregroundStyle(Palette.secondaryInk)
            }
            ForEach(teammate.needs) { need in
                Divider()
                needRow(need, teammateID: teammate.id, save: save)
            }
        }
        .wikiDetailCard()
    }

    private func needRow(_ need: TeammateSave.Need, teammateID: Int, save: TeammateSave) -> some View {
        let complete = need.missing == 0
        return HStack(spacing: 8) {
            needTitle(need)
            CodexBadge(title: "\(need.held)/\(need.target)", tone: complete ? .teal : .gold,
                       symbol: complete ? "checkmark" : nil)
                .monospacedDigit()
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("持有 \(need.held)，需求 \(need.target)\(complete ? "，已齐" : "")")
            if complete {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            } else {
                Button {
                    addToShopping([materialNeed(need, teammateID: teammateID)], save: save, teammateID: teammateID)
                } label: {
                    Image(systemName: "cart.badge.plus")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.blue)
                .accessibilityLabel("把\(itemName(need))加入素材清单")
                .disabled(loading)
            }
        }
    }

    @ViewBuilder private func needTitle(_ need: TeammateSave.Need) -> some View {
        if let name = names[need.id] {
            NavigationLink(value: Route(id: need.id)) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ReferenceItemTitle(title: name, id: need.id, fallback: Palette.blue)
                    MaterialLimitBadge(item: need.id)
                    MaterialProgressBadge(item: need.id, singleLockPerColor: true)
                    Spacer(minLength: 3)
                    Image(systemName: "chevron.right")
                        .font(CodexType.label)
                        .foregroundStyle(Palette.blue)
                        .accessibilityHidden(true)
                }
                .font(CodexType.body)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("teammate-need-" + need.id)
        } else {
            ReferenceItemTitle(title: itemName(need), id: need.id).font(CodexType.body)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func materialNeed(_ need: TeammateSave.Need, teammateID: Int) -> TeammateMaterialNeed {
        TeammateMaterialNeed(memberID: teammateID,
                             item: ShoppingItem(id: need.id, name: itemName(need), quantity: need.missing))
    }

    private func addToShopping(_ materials: [TeammateMaterialNeed], save: TeammateSave, teammateID: Int? = nil) {
        let count = shopping.coverTeammateNeeds(materials, save: save)
        guard count > 0 else { return }
        lastAddition = AdditionFeedback(count: count, teammateID: teammateID)
        WikiHaptics.selection()
    }

    @MainActor private func refresh() async {
        guard scenePhase == .active else { return }
        if usesLANSaves {
            loading = lanSaves == nil && lanStatus == nil
            if let lanSaves {
                apply(lanSaves, unreadable: 0)
            } else {
                saves = []
                loadError = lanStatus
            }
            return
        }
        guard !folderBookmark.isEmpty else {
            saves = []
            loadError = nil
            loading = false
            return
        }
        let bookmark = folderBookmark
        loading = true
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try TeammateSave.read(folderBookmark: bookmark)
            }.value
            guard !Task.isCancelled else { return }
            apply(result.saves, unreadable: result.unreadable)
            if result.bookmark != folderBookmark { folderBookmark = result.bookmark }
        } catch {
            guard !Task.isCancelled else { return }
            loadError = (error as? TeammateSave.ReadError)?.errorDescription ?? "无法读取这个文件夹，请重新选择游戏文件夹。"
        }
        loading = false
    }

    private func apply(_ saves: [TeammateSave], unreadable: Int) {
        if mode != .skills {
            let members = saves.flatMap { $0.skillSquads.flatMap { $0 } + $0.skillReserves }
            var ids = Set(members.flatMap(\.needs).map(\.id))
            if mode == .units {
                for member in members {
                    ids.formUnion(member.details.equipmentItems.map { "item:\($0)" })
                    ids.formUnion(member.details.equipment.flatMap(\.materials).map(\.id))
                }
            }
            names = TeammateMaterialNeed.itemNames(for: ids)
        }
        self.saves = saves
        self.unreadable = unreadable
        if let chosenSlot, !saves.contains(where: { $0.id == chosenSlot }) { self.chosenSlot = nil }
        loadError = nil
        lastAddition = nil
    }
}
