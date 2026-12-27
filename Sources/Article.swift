import SwiftUI

struct ArticleState {
    var weaponPlan: WeaponPlanSelection?
    var mapSelection: String?
    var mapGroup: MapGroupSelection?
    var readOffset: CGFloat?
    var dismantleFromScratch = true
    var dismantleOnlyMissing = false
}

struct MapGroupSelection {
    let id: String
    let markers: Set<String>
}

extension EnvironmentValues {
    @Entry var sendMonsterTracking: (@MainActor (Int) async throws -> String)? = nil
}

struct GameTrackingButton: View {
    let title, accessibilityTitle, identifier: String
    let send: @MainActor () async throws -> String
    @State private var sending = false
    @State private var sentMessage: String?
    @State private var errorMessage = ""
    @State private var showingError = false

    var body: some View {
        Button {
            WikiHaptics.selection()
            sending = true
            sentMessage = nil
            Task {
                defer { sending = false }
                do {
                    sentMessage = try await send()
                } catch {
                    errorMessage = error.localizedDescription
                    showingError = true
                }
            }
        } label: {
            HStack(spacing: 6) {
                if sending {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: sentMessage == nil ? "scope" : "checkmark")
                }
                Text(sending ? "发送中" : sentMessage == nil ? title : "已发送")
            }
            .font(CodexType.small.weight(.semibold))
            .foregroundStyle(sentMessage == nil ? Palette.blue : Palette.green)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(minHeight: 30)
            .background(sentMessage == nil ? Palette.selection : Palette.greenWash, in: .rect(cornerRadius: 8))
            .codexOutline()
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(sending)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(sending ? "正在发送" : sentMessage ?? "")
        .accessibilityIdentifier(identifier)
        .task(id: sentMessage) {
            guard sentMessage != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { sentMessage = nil }
        }
        .alert("发送追踪失败", isPresented: $showingError) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage)
        }
    }
}

struct Article: View {
    let entry: Entry
    var point = ""
    var weaponTree = false
    let catalog: Catalog
    let open: (Route) -> Void
    let openQuest: (String) -> Void
    var position: Binding<String?> = .constant(nil)
    @Binding var state: ArticleState
    var shopSearchTerm = ""
    var shopPurchasableOnly = false
    @AppStorage("wiki.material.dismantleAllowsTargetMaterial") private var dismantleAllowsTargetMaterial = false
    @AppStorage("wiki.material.dismantleAllowsRareMaterials") private var dismantleAllowsRareMaterials = true
    @AppStorage(DismantleSourceFilter.storageKey) private var dismantleSource = DismantleSourceFilter.initial
    @AppStorage(DismantleSourceFilter.repeatableOnlyKey) private var repeatableDismantleDropsOnly = false
    private struct DismantleInput: Equatable, Sendable {
        let item: String
        let source: DismantleSourceFilter
        let repeatableOnly: Bool
        let fromScratch: Bool
        let allowsTargetMaterial: Bool
        let allowsRareMaterials: Bool
        let save: UUID?
    }

    private struct DismantleRowData: Sendable {
        let source: Catalog.DecompositionSource
        let records: [[String]]
        let plan: Catalog.DismantlePlan?
    }

    @State private var dismantleResult: (input: DismantleInput, rows: [DismantleRowData])?
    @State private var choosingConfiguration = false
    @State private var expandedRegionGuideID: String?
    @State private var scrollPosition = ScrollPosition()
    @State private var mapHighlightPulse: Date?
    @Environment(\.materialSaveProgress) private var materialSaveProgress
    @Environment(\.guildSaveProgress) private var guildSaveProgress
    @Environment(\.latestMaterialInventory) private var latestMaterialInventory
    @Environment(\.latestAccessoryRequestMembers) private var latestAccessoryRequestMembers
    @Environment(\.dynamicTypeSize) private var metricTextSize
    @Environment(\.sendMonsterTracking) private var sendMonsterTracking

    private var mapSelection: String? { state.mapSelection }
    private var usesFixedSectionLayout: Bool {
        switch Module.forEntry(entry) {
        case .monster, .material, .weapon, .guildTask: true
        default: false
        }
    }

    private var tracksScrollOffset: Bool {
        entry.kind == "子地图" || usesFixedSectionLayout
    }

    private var links: [[String]] { book.links(entry.id) }

    var body: some View {
        GeometryReader { pane in
            if tracksScrollOffset {
                articleScroll(in: pane)
                    .scrollPosition($scrollPosition)
                    .onAppear {
                        if let offset = state.readOffset { scrollPosition.scrollTo(y: offset) }
                    }
                    .onScrollPhaseChange { _, phase, context in
                        guard phase == .idle else { return }
                        let geometry = context.geometry
                        let offset = max(0, geometry.contentOffset.y + geometry.contentInsets.top)
                        if state.readOffset != offset { state.readOffset = offset }
                    }
            } else {
                articleScroll(in: pane)
                    .scrollPosition(id: position, anchor: .top)
            }
        }
        .background(Palette.paper)
        .questLinks(openQuest)
    }

    private func articleScroll(in pane: GeometryProxy) -> some View {
        let isMap = entry.kind == "子地图"
        return ScrollView(.vertical) {
            Group {
                if usesFixedSectionLayout {
                    VStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                        articleSections(in: pane)
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing,
                               pinnedViews: isMap ? [.sectionHeaders] : []) {
                        articleSections(in: pane)
                    }
                    .scrollTargetLayout(isEnabled: !tracksScrollOffset)
                }
            }
            .padding(WikiPaneStyle.detailInset)
            .frame(width: min(840, pane.size.width), alignment: .leading)
            .frame(width: pane.size.width)
        }
        .accessibilityIdentifier("wiki-detail")
    }

    @ViewBuilder private func articleSections(in pane: GeometryProxy) -> some View {
        heading.id("标题")
        switch Module.forEntry(entry) {
        case .monster: monster
        case .monsterDissection: dissection
        case .material: material
        case .weapon:
            if weaponTree {
                WeaponDiagramPlannerCard(root: entry, graph: .game, focusedID: nil,
                                         savedSelection: $state.weaponPlan, open: open)
            } else {
                weapon
            }
        case .weaponTree, .myEquipment: EmptyView()
        case .accessory: accessory
        case .map: map(viewportHeight: pane.size.height)
        case .guildTask: guildTask
        case .formation:
            if let formation = catalog.formation(for: entry.id) { formationCards(formation) }
        case .arcana:
            if let spell = catalog.arcana(for: entry.id) { arcanaCards(spell) }
        case .blueArt:
            if entry.id == Catalog.blueArtDataEntry.id {
                blueArtDataCards
            } else if let skill = catalog.blueArt(for: entry.id) {
                blueArtCards(skill)
            }
        case .character:
            if let character = catalog.character(for: entry.id) { characterCards(character) }
        case .career: careerCards
        case .shop: shop
        case nil: relatedArticle
        }
    }

    @ViewBuilder private var heading: some View {
        let module = Module.forEntry(entry)
        if (module == .monster || module == .weapon || module == .guildTask || module == .character)
            && metricTextSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 12) {
                headingIcon(module)
                headingText(module)
            }
        } else {
            HStack(alignment: .top, spacing: 12) {
                headingIcon(module)
                headingText(module)
            }
        }
    }

    @ViewBuilder private func headingIcon(_ module: Module?) -> some View {
        if module == .monster {
            MonsterPortrait(config: entry.id)
        } else if module == .monsterDissection {
            MonsterPortrait(config: catalog.dissection(entry.id)?.portrait ?? "")
        } else if module == .character {
            CharacterPortrait(entryID: entry.id)
        } else if module == .weapon {
            WeaponThumbnail(entryID: entry.id, size: 96, fallbackSymbol: entry.equipmentFamily == "盾牌" ? "shield" : "hammer")
        } else if let module, module != .map {
            Image(systemName: module.icon)
                .font(.system(size: 27, weight: .medium)).foregroundStyle(Palette.blue)
                .frame(width: 64, height: 64)
                .background(Palette.card, in: .rect(cornerRadius: 12))
                .codexOutline(radius: 12).accessibilityHidden(true)
        }
    }

    private func headingText(_ module: Module?) -> some View {
        let configuration = module == .monster ? catalog.monsterConfiguration(entry.id) : nil
        let rareLabel = configuration?.rareLabel
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ReferenceItemTitle(title: Catalog.title(entry), id: entry.id).font(CodexType.display)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("article-title")
                if module == .weapon, let direction = entry.weaponArtDirection {
                    WeaponArtDirectionBadges(direction: direction)
                }
                if entry.kind == "配方" { MaterialProgressBadge(recipe: entry.id) }
                if entry.equipment || module == .weapon || module == .accessory {
                    EquipmentLimitBadge(id: entry.id)
                    MaterialProgressBadge(equipment: Catalog.accessoryGameID(entry.id) ?? entry.id)
                }
                if module == .accessory { OwnedAccessoryBadge(id: entry.id) }
                if module == .monster, let title = catalog.monsterStrength(entry.id).badge {
                    CodexBadge(title: title, tone: rareLabel == nil ? .blue : .gold).fixedSize()
                }
                if module == .monsterDissection, let capture = catalog.dissection(entry.id) {
                    MonsterMarkBadges(marks: capture.marks)
                }
                if module == .material { MaterialProgressBadge(item: entry.id) }
                if module == .map { MaterialProgressBadge(map: entry.number) }
                if entry.kind == "商店" { MaterialProgressBadge(shop: entry.id, items: []) }
            }
            if module == .material {
                MaterialLimitBadge(item: entry.id, showsCount: true)
            }
            if module == .monster {
                let rarity = entry.value("怪物类型")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { monsterBadges(rarity, rareLabel: rareLabel) }
                    VStack(alignment: .leading, spacing: 4) { monsterBadges(rarity, rareLabel: rareLabel) }
                }
                if let marks = configuration?.marks, !marks.isEmpty {
                    HStack(spacing: 4) { MonsterMarkBadges(marks: marks) }
                }
                if let sendMonsterTracking, entry.id.hasPrefix("monster:"),
                   let number = Int(entry.id.dropFirst("monster:".count)) {
                    GameTrackingButton(title: "追踪怪物", accessibilityTitle: "在游戏中追踪怪物",
                                       identifier: "track-monster-in-game") { try await sendMonsterTracking(number) }
                        .id(number)
                }
            } else if module != .accessory {
                let subtitle = Catalog.caption(entry)
                if !subtitle.isEmpty {
                    Text(subtitle).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
            }
            let description = entry.value("说明")
            if module != .guildTask, module != .accessory, !description.isEmpty {
                Text(QuestReferences.text(description)).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .layoutPriority(1)
    }

    @ViewBuilder private func monsterBadges(_ rarity: String, rareLabel: String?) -> some View {
        if !rarity.isEmpty { CodexBadge(title: rarity, tone: rarity.contains("稀有怪") ? .gold : .plain) }
        if let rareLabel, !rarity.contains("稀有怪") { CodexBadge(title: rareLabel, tone: .gold) }
        if catalog.captures.contains(entry.id) { CodexBadge(title: "有捕获记录", tone: .teal) }
        if catalog.dragons.contains(entry.id) { CodexBadge(title: "龙族", tone: .blue) }
    }

    @ViewBuilder private var dissection: some View {
        if let capture = catalog.dissection(entry.id) {
            card("来源怪物", id: "捕获来源", icon: "pawprint") {
                if capture.sources.isEmpty {
                    Text("暂无已确认的怪物来源").foregroundStyle(Palette.secondaryInk)
                } else {
                    monsterSources(capture.sources, insideCard: true, sortByStrength: true)
                }
            }
            card("分解可能获得", id: "捕获物分解", icon: "scissors") {
                ForEach(capture.groups.indices, id: \.self) { index in
                    let group = capture.groups[index]
                    if capture.groups.count > 1 {
                        if index > 0 { Divider() }
                        let names = Set(group.sources.map { $0[1] }).sorted().joined(separator: "、")
                        Text(names.isEmpty ? "第 \(index + 1) 组 · 来源待确认" : "第 \(index + 1) 组 · \(names)")
                            .font(CodexType.small.weight(.semibold)).foregroundStyle(Palette.secondaryInk)
                    }
                    records(group.products, compact: true) { row in
                        link(row[1], detail: "", route: Route(id: row[0]), minHeight: 44,
                             inlineAmount: row[2].isEmpty ? nil : quantity(row[2]))
                    }
                }
            }
        }
    }

    @ViewBuilder private var monster: some View {
        let configs = catalog.monsterConfigurations(named: entry.name)
        if configs.count > 1 {
            Button {
                WikiHaptics.selection()
                choosingConfiguration = true
            } label: {
                Label("配置 \(entry.number) · 切换同名配置", systemImage: "list.bullet")
            }
                .frame(minHeight: 44, alignment: .leading).accessibilityIdentifier("monster-configurations")
                .sheet(isPresented: $choosingConfiguration) {
                    CatalogOptionPicker(title: "切换同名配置", options: configs, label: \.label,
                                        labelColor: { $0.rareLabel == nil ? Palette.ink : Palette.gold }) {
                        open(Route(id: $0.id))
                    }
                }
        }
        let prices = book.query("""
            select distinct e.name,p.value->>1 from item_source s join entry e on e.id=s.item
            join json_each(e.fields) p on p.value->>0='基础卖价'
            where s.target=? and json_extract(e.fields,'$[0][1]')='捕获物' order by e.name
            """, [entry.id])
        let capture = combined(prices.first.map { $0[1] + " 金" } ?? "", entry.value("属性弱点"))
        CodexMetric(title: "捕获售价 / 弱点", value: capture.isEmpty ? "-" : capture, accent: true).id("战斗")
        if prices.count > 1 {
            ForEach(prices, id: \.self) { price in
                Text(combined(price[0], "基础卖价 " + price[1] + " 金")).font(CodexType.small)
            }
        }
        let configuration = catalog.monsterConfiguration(entry.id)
        let monsterIDs = configuration?.ids ?? [entry.id]
        let encounters = Set(monsterIDs.compactMap { Int($0.dropFirst("monster:".count)) })
        locationMaps("出现地点", id: "出现", locations: configuration?.locations ?? [], encounterIDs: encounters)
        dropRequirements
        card("掉落与分解素材", id: "掉落") {
            let loot = book.query("""
                select e.id,e.name,
                    case when json_extract(e.fields,'$[0][1]')='捕获物' then '捕获 · '||s.method else s.method end,
                    s.amount,s.chance,s.note
                from item_source s
                join entry e on e.id=s.item where s.target=?
                union all
                select distinct e.id,e.name,'捕获物分解',coalesce(d.amount,''),'',coalesce(d.note,'')
                from edge g join item_source s on s.item=g.a join entry e on e.id=g.b
                left join relation_detail d on (g.a,g.b,g.label)=(d.a,d.b,d.label)
                where s.target=? and g.label='捕获物分解'
                order by 3,2
                """, [entry.id, entry.id])
            if loot.isEmpty { Text("暂无已确认的产出记录").foregroundStyle(Palette.secondaryInk) }
            else {
                CodexTable(columns: ["素材与用途", "途径", "概率"], rows: loot, makeRow: { row in
                    let amount = quantity(row[3])
                    let title = amount.isEmpty ? row[1] : row[1] + "\u{00A0}" + amount
                    let chance = shortChance(row[4]).replacingOccurrences(of: "满足条件时 ", with: "", options: .anchored)
                    let gains = row[2].hasPrefix("捕获 · ") ? catalog.dissection(row[0])?.tradePointsCaption ?? "" : ""
                    let tradePoints = gains.isEmpty ? "" : "出售增加交易度 · " + gains
                    let note = [combined(splitNote(row[5]), chanceNote(row[4])), tradePoints]
                        .filter { !$0.isEmpty }.joined(separator: "\n")
                    return CodexTableRow(title: title, note: note,
                                         tag: row[2], number: chance, route: catalog.visibleRoute(Route(id: row[0])),
                                         progressDrop: .init(item: row[0], monster: entry.id, method: row[2]))
                }, open: open, eagerRows: true)
            }
        }
        if !book.query("select 1 from model where config=?", [entry.id]).isEmpty {
            card("三维模型", id: "模型", icon: "cube.transparent") {
                Text("暂未提供")
                    .font(CodexType.small)
                    .foregroundStyle(Palette.secondaryInk)
            }
            .accessibilityIdentifier("monster-model-placeholder")
        }
    }

    @ViewBuilder private var dropRequirements: some View {
        let isMonster = entry.kind == "怪物"
        let sourceID = isMonster ? "s.target" : "s.item"
        let requirements = book.query("""
            with required(bookID, dropName) as (
                select distinct b.id, d.name from item_source s
                join edge requirement on requirement.a=s.target and requirement.label='追加掉落需要持有'
                join entry b on b.id=requirement.b and b.name=s.note
                join entry d on d.id=s.item
                where \(sourceID)=? and s.method in ('追加1','追加2')
                    and (b.name like '%辞典' or b.name like '%词典' or b.name like '%百科')
            ), rewards(bookID, taskID) as (
                select distinct g.b, t.id from edge g join entry t on t.id=g.a
                where g.label='领取奖励' and t.kind='公会任务' and g.b in (select bookID from required)
            )
            select b.id,b.name,coalesce(t.id,''),coalesce(t.name,''),
                coalesce((select j.value->>1 from json_each(t.fields) j where j.value->>0='完成要求' limit 1),''),
                group_concat(distinct r.dropName)
            from required r join entry b on b.id=r.bookID
            left join rewards g on g.bookID=b.id left join entry t on t.id=g.taskID
            group by b.id,t.id order by b.name,t.sequence,t.id
            """, [entry.id])
        if !requirements.isEmpty {
            card("掉落要求", id: "掉落要求", icon: "book.closed") {
                records(requirements, compact: true) { row in
                    let appliesTo = isMonster ? "追加掉落：" + row[5].replacingOccurrences(of: ",", with: "、") : "追加掉落"
                    let title = "需要持有" + row[1]
                    if let task = row[2].isEmpty ? nil : catalog.visibleRoute(Route(id: row[2])) {
                        let details = [appliesTo, row[3], row[4]].filter { !$0.isEmpty }.joined(separator: "\n")
                        Button { open(task) } label: {
                            rowLabel(title, detail: details, minHeight: 44, titleID: row[0])
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("查看公会任务")
                    } else {
                        rowLabel(title, detail: appliesTo, isLink: false, minHeight: 44, titleID: row[0])
                    }
                }
            }
        }
    }

    private func locationMaps(_ title: String, id: String, locations: [MapLocation],
                              showsLocationList: Bool = true, encounterIDs: Set<Int>? = nil) -> some View {
        card(title, id: id, icon: "map") {
            if locations.isEmpty { Text("-").foregroundStyle(Palette.secondaryInk) }
            let maps = locations.filter(catalog.canShowMap)
            let saved = mapSelection ?? ""
            let selected = maps.contains(where: { $0.markers.contains(saved) }) ? saved : point
            if let current = maps.first(where: { $0.markers.contains(selected) }) ?? maps.first {
                let markers = current.markers
                if maps.count > 1 || !showsLocationList {
                    ScrollView(.horizontal) {
                        LazyHStack {
                            ForEach(maps) { location in
                                Button {
                                    if location.id != current.id { WikiHaptics.selection() }
                                    state.mapSelection = location.markers.first
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(location.place)
                                        MaterialProgressBadge(source: entry.id, map: location.map, markers: location.markers)
                                    }
                                }
                                    .buttonStyle(.plain)
                                    .codexChip(active: location.id == current.id)
                                    .accessibilityAddTraits(location.id == current.id ? .isSelected : [])
                                    .accessibilityIdentifier("location-map-tag-" + location.id)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                let activeMarker = markers.contains(selected) ? selected : markers.first ?? ""
                let configurations = encounterIDs.map { ids in Dictionary(uniqueKeysWithValues: markers.map { ($0, ids) }) }
                AtlasMap(code: current.map, filter: Set(markers), encounterConfigurations: configurations, selection: Binding(
                    get: { activeMarker },
                    set: { state.mapSelection = $0 }
                )).id(current.id)
                if !showsLocationList {
                    gatheringRates(map: current.map, marker: activeMarker, item: entry.id)
                }
            }
            let listed = showsLocationList ? locations : locations.filter { !catalog.canShowMap($0) }
            if !listed.isEmpty {
                records(listed, compact: true) { location in
                    let markers = location.markers
                    let marker = markers.contains(selected) ? selected : markers.first ?? ""
                    link(location.place, detail: "", route: Route(id: "map:" + location.map, point: marker),
                         minHeight: 44, progressBadge: MaterialProgressBadge(source: entry.id, map: location.map, markers: markers))
                }
            }
        }
    }

    @ViewBuilder private var material: some View {
        acquisitionSources(for: entry, showsMonsterDrops: false)
        let gathering = book.query("""
            select s.map,e.name,coalesce(ms.area,''),s.marker
            from item_source s join entry e on e.id=s.target
            left join marker m on (m.map,m.marker)=(s.map,s.marker)
            left join map_sheet ms on ms.code=s.map
            where s.item=? and s.map<>'' order by e.name,s.target,m.point,s.marker
            """, [entry.id])
        let dropRows = book.query("""
            select e.id,e.name,s.item,s.method from item_source s join entry e on e.id=s.target
            where s.item=? and s.map='' and e.kind='怪物'
            union
            select e.id,e.name,s.item,s.method
            from edge g join item_source s on s.item=g.a join entry e on e.id=s.target
            where g.b=? and g.label='捕获物分解' and e.kind='怪物'
            order by 2,1
            """, [entry.id, entry.id])
        if !dropRows.isEmpty {
            let encounters = catalog.mergingMonsterRows(dropRows.map { Array($0.prefix(2)) })
            let dropsByName = Dictionary(grouping: dropRows, by: { $0[1] }).mapValues { rows in
                Set(rows.map { MaterialProgressRules.Drop(item: $0[2], monster: $0[0], method: $0[3]) })
            }
            dropRequirements
            card("怪物掉落", id: "怪物来源") {
                monsterSources(encounters, insideCard: true, sortByStrength: true, dropsByName: dropsByName)
            }
        }
        if !gathering.isEmpty {
            let locations = Dictionary(grouping: gathering, by: { WikiMapIndex.shared.canonical($0[0]) }).map { map, rows in
                let name = rows[0][1]
                let area = rows[0][2]
                return MapLocation(map: map, place: area == name ? name : combined(area, name), markers: rows.map { $0[3] })
            }.sorted {
                let order = $0.place.localizedStandardCompare($1.place)
                return order == .orderedSame ? $0.map < $1.map : order == .orderedAscending
            }
            locationMaps("地图采集与挖掘点", id: "采集来源", locations: locations, showsLocationList: false)
        }
        let decomposition = catalog.decompositionSources(for: entry.id)
        if !decomposition.isEmpty {
            dismantleCard(decomposition)
        }
        card("", id: "用途") {
            DisclosureGroup {
                DeferredArticleContent {
                    let usages = book.query("""
                        select distinct e.id,e.name,g.label,coalesce(d.amount,''),coalesce(d.note,'')
                        from edge g join entry e on e.id=g.a
                        left join relation_detail d on (g.a,g.b,g.label)=(d.a,d.b,d.label)
                        where g.b=? and (g.label glob '材料 ×*' or g.label='收集目标'
                          or (g.label='消耗材料' and not exists (select 1 from edge q
                            where q.a=g.a and q.b=g.b and q.label glob '材料 ×*')))
                        order by e.kind,e.name,g.label
                        """, [entry.id])
                    if usages.isEmpty { Text("暂无已确认的用途").foregroundStyle(Palette.secondaryInk) }
                    records(usages) { row in
                        let note = row[2] == "收集目标" ? "" : row[4]
                        link(row[1], detail: combined(row[2], row[2].hasPrefix("材料 ×") ? "" : quantity(row[3]), note),
                             route: Route(id: row[0]))
                    }
                }
            } label: {
                Text("锻造与委托用途").font(CodexType.title).accessibilityAddTraits(.isHeader)
            }
            .id(entry.id)
        }
    }

    private func dismantleCard(_ sources: [Catalog.DecompositionSource]) -> some View {
        let progress = materialSaveProgress
        let input = DismantleInput(item: entry.id, source: dismantleSource,
                                   repeatableOnly: dismantleSource == .monsters && repeatableDismantleDropsOnly,
                                   fromScratch: state.dismantleFromScratch,
                                   allowsTargetMaterial: dismantleSource == .all && dismantleAllowsTargetMaterial,
                                   allowsRareMaterials: dismantleSource != .all || dismantleAllowsRareMaterials,
                                   save: dismantleSource == .all ? progress?.snapshotID : nil)
        return card("装备拆解", id: "装备拆解来源") {
            DismantleSourceToggles(selection: $dismantleSource, repeatableOnly: $repeatableDismantleDropsOnly)
                .font(CodexType.body)
            if input.source == .all {
                dismantlePlanOptions()
            }
            if let result = dismantleResult, result.input == input {
                dismantleResults(result.rows, input: input)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityLabel("正在加载装备拆解来源")
            }
        }
        .task(id: input) {
            guard dismantleResult?.input != input else { return }
            let worker = Task.detached(priority: .userInitiated) {
                Self.loadDismantleRows(sources, input: input, progress: progress)
            }
            let rows = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            dismantleResult = (input, rows)
        }
    }

    nonisolated private static func loadDismantleRows(_ sources: [Catalog.DecompositionSource], input: DismantleInput,
                                         progress: MaterialSaveProgress?) -> [DismantleRowData] {
        guard !Task.isCancelled else { return [] }
        let monsters = input.source == .monsters
        let records = acquisitionRecords(for: sources.map(\.equipment), showsMonsterDrops: monsters,
                                         shopsAndChestsOnly: !monsters, repeatableMonsterDropsOnly: input.repeatableOnly)
        if input.source != .all {
            return sources.compactMap { source in
                let rows = records[source.id, default: []].filter { $0[5] == (monsters ? "2" : "0") }
                return rows.isEmpty ? nil : DismantleRowData(source: source, records: rows, plan: nil)
            }
        }
        let stock = input.fromScratch ? [:] : progress?.craftingInventory ?? [:]
        let plans = Catalog.dismantlePlans(for: input.item, sources: sources, fromScratch: input.fromScratch,
                                            allowsTargetMaterial: input.allowsTargetMaterial,
                                            allowsRareMaterials: input.allowsRareMaterials, progress: progress)
        let difficulty = plans.mapValues { $0.difficulty(stock: stock) }
        let sorted = sources.sorted { lhs, rhs in
            switch (difficulty[lhs.id], difficulty[rhs.id]) {
            case (.some(let first), .some(let second)): return first < second
            case (.some, .none): return true
            default: return false
            }
        }
        return sorted.map { DismantleRowData(source: $0, records: records[$0.id, default: []], plan: plans[$0.id]) }
    }

    @ViewBuilder private func dismantleResults(_ rows: [DismantleRowData], input: DismantleInput) -> some View {
        if rows.isEmpty {
            Text(input.repeatableOnly ? "暂无可重复刷取的装备掉落。"
                 : input.source == .monsters ? "暂无怪物掉落可拆解出此素材的装备。" : "暂无商店出售可拆解出此素材的装备。")
                .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        } else {
            let missingStock = state.dismantleOnlyMissing ? materialSaveProgress?.craftingInventory : nil
            records(rows, compact: true) { row in
                if input.source == .all {
                    dismantleRow(row.source, plan: row.plan, sourceRecords: row.records, missingStock: missingStock)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        dismantleEquipmentLink(row.source)
                        records(row.records, compact: true) { acquisition in
                            acquisitionLink(acquisition, minHeight: 44, marksMonsterDrops: input.source == .monsters,
                                            showsOnceOnlyMark: !input.repeatableOnly)
                        }
                    }
                }
            }
            .id(input.source)
        }
    }

    private func dismantlePlanOptions() -> some View {
        let stock = materialSaveProgress?.craftingInventory
        let onlyMissing = state.dismantleOnlyMissing && stock != nil
        let fromScratch = state.dismantleFromScratch
        return Group {
            Toggle("从头开始制作", isOn: $state.dismantleFromScratch)
                .font(CodexType.body)
                .accessibilityIdentifier("dismantle-from-scratch")
            if !fromScratch {
                Text(stock == nil ? "当前阶段按最后一道配方计算。"
                     : "当前阶段优先从已持有的装备接续。")
                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
            Toggle("允许消耗当前素材", isOn: $dismantleAllowsTargetMaterial)
                .font(CodexType.body)
                .accessibilityHint("把需要用到当前素材的配方也纳入制作路线")
                .accessibilityIdentifier("dismantle-allows-target-material")
            Toggle(isOn: $dismantleAllowsRareMaterials) {
                HStack(spacing: 6) {
                    Text("考虑稀有素材")
                    CodexBadge(title: "单周目限量 1～2 个", tone: .purple, symbol: "diamond", iconOnly: true)
                }
            }
            .font(CodexType.body)
            .accessibilityHint("关闭后排除会消耗单周目限量一到两个素材的配方")
            .accessibilityIdentifier("dismantle-allows-rare-materials")
            Picker("材料统计", selection: Binding(
                get: { onlyMissing }, set: { state.dismantleOnlyMissing = $0 }
            )) {
                Text("全部材料").tag(false)
                Text("只看缺口").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(stock == nil)
            .accessibilityIdentifier("dismantle-material-scope")
            if stock == nil {
                Text("读取存档后可查看缺口。")
                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    private func dismantleEquipmentLink(_ source: Catalog.DecompositionSource, detail: String = "") -> some View {
        link(source.equipment.name, detail: detail, route: Route(id: source.id),
             quantityTag: source.amount.isEmpty ? nil : quantity(source.amount))
    }

    private func dismantleRow(_ source: Catalog.DecompositionSource, plan: Catalog.DismantlePlan?,
                              sourceRecords: [[String]], missingStock: [UInt32: Int]?) -> some View {
        let materials = dismantleMaterials(plan?.materials.values.map { $0 } ?? [], missingStock: missingStock)
        let requirements = dismantleMaterials(plan?.requirements.values.map { $0 } ?? [], missingStock: missingStock)
        let status: String
        if let plan {
            if plan.steps.isEmpty {
                status = "已持有，可直接拆解"
            } else {
                let quantity = materials.reduce(0) { $0 + $1.quantity }
                let counted = "\(materials.count) 种\(missingStock == nil ? "素材" : "缺口")"
                let total = materials.contains(where: \.unknownQuantity) ? counted : "\(counted) ×\(quantity)"
                let fee = plan.hasUnknownFee ? "部分费用未收录" : plan.fee.formatted() + " 金"
                let start = plan.heldStartingEquipment != nil
                    ? plan.steps.first?.base.map { "从已持有的" + $0.name + "开始" }
                    : plan.base.map { "底材 " + $0.name }
                status = combined(start ?? "", "\(plan.steps.count) 步", total, fee)
            }
        } else if catalog.hasDismantleRecipe(for: source.id) {
            if !dismantleAllowsRareMaterials {
                status = "未找到符合素材选项的制作路线"
            } else {
                status = dismantleAllowsTargetMaterial ? "未找到可用的制作路线" : "未找到不消耗\(entry.name)的制作路线"
            }
        } else {
            status = "制作配方未收录"
        }
        let targetBalance = plan.map { dismantleTargetBalance(source, plan: $0) } ?? ""
        let blockedNames = if let plan {
            Array(Set(plan.blockedInputs.keys.compactMap { id in
                let name = plan.materials[id]?.name ?? plan.requirements[id]?.name ?? (plan.base?.id == id ? plan.base?.name : nil)
                return name.map { $0 + MaterialStock.suffix(item: id, inventory: latestMaterialInventory) }
            })).sorted()
        } else {
            [String]()
        }
        let blockedDetail = blockedNames.isEmpty ? "" : "受限 " + blockedNames.prefix(3).joined(separator: "、")
            + (blockedNames.count > 3 ? "等 \(blockedNames.count) 项" : "")
        let badge = plan.map { MaterialProgressBadge(reasons: $0.lockReasons(for: $0.blockedInputs.keys)) }
        return VStack(alignment: .leading, spacing: 4) {
            dismantleEquipmentLink(source, detail: plan?.steps.isEmpty == true ? status : "")
            records(sourceRecords, compact: true) { row in
                acquisitionLink(row, minHeight: 44)
            }
            if let plan, !plan.steps.isEmpty {
                DisclosureGroup {
                    ForEach(plan.steps, id: \.id) { step in
                        let inputs = step.materials.map(\.id) + step.requirements.map(\.id) + [step.base?.id].compactMap { $0 }
                        link(step.name, detail: "", route: Route(id: step.id), minHeight: 36,
                             progressBadge: MaterialProgressBadge(reasons: plan.lockReasons(for: inputs)))
                    }
                    if let base = plan.base, missingStock.map({ base.missing(in: $0) > 0 }) ?? true {
                        link(base.name, detail: "起始底材", route: Route(id: base.id), minHeight: 36,
                             progressBadge: MaterialProgressBadge(reasons: plan.lockReasons(for: [base.id])))
                    }
                    ForEach(requirements) { requirement in
                        link(requirement.name, detail: "配方要求", route: Route(id: requirement.id), minHeight: 36,
                             progressBadge: MaterialProgressBadge(reasons: plan.lockReasons(for: [requirement.id])))
                    }
                    ForEach(materials) { material in
                        let amount = material.unknownQuantity
                            ? (material.quantity > 0 ? "至少 ×\(material.quantity)" : "数量未收录")
                            : "×\(material.quantity)"
                        link(material.name, detail: "", route: Route(id: material.id), minHeight: 36, inlineAmount: amount,
                             progressBadge: MaterialProgressBadge(reasons: plan.lockReasons(for: [material.id])))
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("制作明细")
                            if let badge { badge }
                        }
                        Text(combined(status, targetBalance, blockedDetail)).foregroundStyle(Palette.secondaryInk)
                    }
                }
                .font(CodexType.small)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            } else if plan == nil {
                Text(status).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    private func dismantleTargetBalance(_ source: Catalog.DecompositionSource, plan: Catalog.DismantlePlan) -> String {
        let material = plan.materials[entry.id]
        let base = plan.base?.id == entry.id ? plan.base?.quantity ?? 0 : 0
        let consumed = (material?.quantity ?? 0) + base
        if material?.unknownQuantity == true { return "消耗当前素材，净得数量未知" }
        guard consumed > 0 else { return "" }
        let cost = "消耗当前素材 ×\(consumed)"
        guard let amount = Int(source.amount), let yield = plan.steps.last?.yield else {
            return combined(cost, "净得数量未知")
        }
        let balance = amount * yield - consumed
        return combined(cost, balance < 0 ? "净消耗 ×\(-balance)" : "净得 ×\(balance)")
    }

    private func dismantleMaterials(_ items: [Catalog.DismantleMaterial],
                                    missingStock: [UInt32: Int]?) -> [Catalog.DismantleMaterial] {
        let visible = missingStock.map { stock in
            items.compactMap { item -> Catalog.DismantleMaterial? in
                var result = item
                result.quantity = item.missing(in: stock)
                return result.quantity > 0 || result.unknownQuantity ? result : nil
            }
        } ?? items
        return visible.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private func monsterSources(_ encounters: [[String]], insideCard: Bool = false, sortByStrength: Bool = false,
                                dropsByName: [String: Set<MaterialProgressRules.Drop>] = [:]) -> some View {
        let groups = Dictionary(grouping: encounters, by: { $0[1] })
        let sources = groups.compactMap { name, configurations -> (name: String, id: String, strength: MonsterStrength, marks: MonsterMarks)? in
            let source: [String]?
            if sortByStrength {
                source = configurations.min {
                    let left = catalog.monsterStrength($0[0])
                    let right = catalog.monsterStrength($1[0])
                    if left != right { return left < right }
                    return $0[0].localizedStandardCompare($1[0]) == .orderedAscending
                }
            } else {
                let mapped = configurations.first {
                    catalog.monsterConfiguration($0[0])?.locations.contains(where: catalog.canShowMap) == true
                }
                let located = configurations.first { catalog.monsterConfiguration($0[0])?.locations.isEmpty == false }
                source = mapped ?? located ?? configurations.first
            }
            guard let id = source?.first else { return nil }
            let marks = configurations.reduce(into: MonsterMarks()) { marks, config in
                marks.formUnion(catalog.monsterConfiguration(config[0])?.marks ?? [])
            }
            return (name, id, catalog.monsterStrength(id), marks)
        }.sorted {
            if sortByStrength, $0.strength != $1.strength { return $0.strength < $1.strength }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return records(sources, compact: insideCard) { source in
            let rareLabel = catalog.monsterConfiguration(source.id)?.rareLabel
            Button { open(Route(id: source.id)) } label: {
                HStack(spacing: 8) {
                    MonsterPortrait(config: source.id, size: 32)
                    Text(source.name).font(CodexType.body.weight(.semibold))
                        .foregroundStyle(rareLabel == nil ? Palette.blue : Palette.gold)
                    MonsterMarkBadges(marks: source.marks)
                    if sortByStrength, let title = source.strength.badge {
                        CodexBadge(title: title, tone: rareLabel == nil ? .blue : .gold).fixedSize()
                    }
                    if let drops = dropsByName[source.name] {
                        MaterialProgressBadge(drops: drops)
                    }
                }
                .padding(insideCard ? 0 : 10)
                .frame(maxWidth: .infinity, minHeight: insideCard ? 44 : 52, alignment: .leading)
                .background {
                    if !insideCard { Palette.card.clipShape(.rect(cornerRadius: 8)).codexOutline() }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(rareLabel ?? "")
            .accessibilityIdentifier((insideCard ? "task-target-" : "material-source-") + source.name)
        }
    }

    @ViewBuilder private var weapon: some View {
        let isShield = entry.equipmentFamily == "盾牌"
        metricPair(isShield ? "物理回避" : "物理 / 术法",
                   isShield ? entry.value("物理回避") : combined(entry.value("物理攻击"), entry.value("术法攻击")),
                   isShield ? "术法回避" : "物理防御",
                   entry.value(isShield ? "术法回避" : "物理防御")).id("属性")
        equipmentSpecialEffects
        if !isShield {
            card("", id: "其他武器属性") {
                DisclosureGroup("其他武器属性") {
                    fields(entry, keys: ["术法防御", "物理回避", "术法回避", "伤害类型"])
                    let direction = entry.weaponArtDirection?.title ?? entry.value("武技派生")
                    if !direction.isEmpty {
                        LabeledContent("武技派生", value: direction)
                    }
                }
                .font(CodexType.small)
            }
        }
        let weaponLinks = links
        let arts = weaponLinks.filter { $0[3] == "已核实武器技" }
        if !arts.isEmpty {
            card("武器技", id: "武器技") {
                records(arts) { row in
                    link(row[1], detail: "", route: Route(id: row[0]))
                }
            }
        }
        acquisitionSources(for: entry)
        let gameID = entry.edition == "重制版解析" ? entry.id :
            weaponLinks.first { $0[3] == "重制版同形态资料" && $0[4] == "out" }?[0]
        dismantleProducts(for: gameID ?? entry.id)
        weaponDiagram(entry, gameID: gameID)
    }

    @ViewBuilder private var equipmentSpecialEffects: some View {
        equipmentEffectCard(EquipmentSpecialEffects.filter, icon: "sparkles", effects: EquipmentSpecialEffects.hidden[entry.id])
        equipmentEffectCard("附加效果", icon: nil, effects: EquipmentSpecialEffects.additional[entry.id])
    }

    @ViewBuilder private func equipmentEffectCard(_ title: String, icon: String?, effects: [String]?) -> some View {
        if let effects {
            card(title, id: title, icon: icon) {
                ForEach(effects, id: \.self) { effect in
                    Text(effect).font(CodexType.body)
                }
            }
        }
    }

    @ViewBuilder private func weaponDiagram(_ weapon: Entry, gameID: String?) -> some View {
        let game = WeaponDiagramGraph.game
        if let gameID, let root = game.root(for: gameID) {
            weaponDiagramCard(root: root, graph: game, focusedID: gameID)
        } else if weapon.kind == "武器", let root = WeaponDiagramGraph.guide.root(for: weapon.id) {
            weaponDiagramCard(root: root, graph: .guide, focusedID: weapon.id)
        }
    }

    private func weaponDiagramCard(root: Entry, graph: WeaponDiagramGraph, focusedID: String) -> some View {
        card("", id: "派生图") {
            WeaponDiagramPlannerCard(root: root, graph: graph, focusedID: focusedID,
                                     savedSelection: $state.weaponPlan, open: open)
        }
    }

    private func acquisitionRecords(for item: Entry, showsMonsterDrops: Bool = true,
                                    shopsAndChestsOnly: Bool = false, repeatableMonsterDropsOnly: Bool = false) -> [[String]] {
        Self.acquisitionRecords(for: [item], showsMonsterDrops: showsMonsterDrops,
                                shopsAndChestsOnly: shopsAndChestsOnly,
                                repeatableMonsterDropsOnly: repeatableMonsterDropsOnly)[item.id, default: []]
    }

    nonisolated private static func acquisitionRecords(for items: [Entry], showsMonsterDrops: Bool,
                                           shopsAndChestsOnly: Bool, repeatableMonsterDropsOnly: Bool) -> [String: [[String]]] {
        let requested = items.map { item in
            [item.id, Catalog.accessoryGameID(item.id) ?? "",
             item.equipment && item.equipmentFamily != "饰品" ? "1" : "0", item.kind == "饰品" ? "1" : "0"]
        }
        guard !requested.isEmpty, let bytes = try? JSONEncoder().encode(requested) else { return [:] }
        let rows = book.query("""
            with requested(owner, accessory, related, guideAccessory) as (
                select value->>0, value->>1, value->>2, value->>3 from json_each(?1)
            ), forms(owner,id,guideAccessory) as (
                select owner,owner,guideAccessory from requested
                union select owner,accessory,guideAccessory from requested where accessory<>''
                union select owner,b,guideAccessory from requested join edge on a=owner
                    where related='1' and label='重制版同形态资料'
                union select owner,a,guideAccessory from requested join edge on b=owner
                    where related='1' and label='重制版同形态资料'
            ), sources as (
                select f.owner,e.id,e.name,
                       case g.label
                           when '普通商品' then '商店购买'
                           when '交易解锁商品' then '交易解锁后购买'
                           when '获得物品' then case when e.id glob 'recipe:improve:*' then '强化' else '制作' end
                           when '领取奖励' then '公会任务奖励'
                           when '宝箱奖励' then '宝箱'
                           else g.label end as method,
                       case when e.kind='商店' then coalesce(
                           (select nullif(j.value->>1,'') from json_each(e.fields) j
                            where j.value->>0='城市' limit 1),
                           (select group_concat(city.name,' / ') from edge location
                            join entry city on city.id=location.b
                            where location.a=e.id and location.label='所在城市'),'')
                       else coalesce((select j.value->>1 from json_each(e.fields) j
                                      where j.value->>0='配方范围' limit 1),'') end as context,
                       coalesce(d.note,'') as note,
                       case e.kind when '商店' then 0 when '宝箱' then 1 when '公会任务' then 3 else 4 end as priority,
                       case when g.label='普通商品' then f.id else '' end as stockItem,
                       case when e.kind='宝箱' then coalesce((
                           select group_concat(substr(location.b,5)) from edge location
                           where location.a=e.id and location.label='宝箱位置' and location.b glob 'map:*'
                       ),'') else '' end as chestMaps
                from forms f join edge g on g.b=f.id join entry e on e.id=g.a
                left join relation_detail d using(a,b,label)
                where (e.kind='商店' and g.label in ('普通商品','交易解锁商品'))
                   or (e.kind='宝箱' and g.label='宝箱奖励')
                   or (?3='0' and e.kind='公会任务' and g.label='领取奖励')
                   or (?3='0' and f.guideAccessory='0' and e.kind='配方' and g.label='获得物品')
                union
                select f.owner,e.id,e.name,'怪物掉落',s.method,s.chance,2,s.item,''
                from forms f join item_source s on s.item=f.id join entry e on e.id=s.target
                where ?3='0' and ?2='1' and e.kind='怪物'
                    and (?4='0' or exists (select 1 from spawn p where p.config=s.target
                                            and p.map<>'' and p.origin='野外刷新' and p.once_only=0))
            )
            select id,name,method,context,note,priority,group_concat(nullif(stockItem,'')),chestMaps,owner
            from sources group by owner,id,name,method,context,note,priority,chestMaps
            order by priority,(priority=0 and context=''),context,name,method,id
            """, [String(decoding: bytes, as: UTF8.self), showsMonsterDrops ? "1" : "0",
                  shopsAndChestsOnly ? "1" : "0", repeatableMonsterDropsOnly ? "1" : "0"])
        return Dictionary(grouping: rows, by: { $0[8] }).mapValues { records in
            records.map { Array($0.prefix(8)) }
        }
    }

    private func acquisitionLink(_ row: [String], minHeight: CGFloat = 52, marksMonsterDrops: Bool = false,
                                 showsOnceOnlyMark: Bool = true) -> some View {
        let isShop = row[5] == "0"
        let title = isShop ? combined(row[3], row[1]) : row[1]
        let context = isShop ? (row[3].isEmpty ? "城市未收录" : "") : row[3]
        let isRecipe = row[2] == "制作" || row[2] == "强化"
        let method = row[2] == "强化" ? "" : row[2]
        let items = row[6].split(separator: ",").map(String.init)
        let chestMaps = row[7].split(separator: ",").map(String.init)
        let condition = isShop ? MaterialProgressRules.shopCondition(shop: row[0], items: items) : ""
        let access = isShop && MaterialProgressRules.shopAccess[row[0]] != nil
            ? MaterialProgressRules.shopAccessDescription(shop: row[0], city: row[3]) : ""
        let badge: MaterialProgressBadge?
        let monsterDrop = marksMonsterDrops && row[5] == "2"
        if isShop {
            badge = MaterialProgressBadge(shop: row[0], items: items, requiresTradePoints: row[2] == "交易解锁后购买")
        } else if isRecipe {
            badge = MaterialProgressBadge(recipe: row[0])
        } else if monsterDrop {
            badge = MaterialProgressBadge(drops: Set(items.map {
                MaterialProgressRules.Drop(item: $0, monster: row[0], method: row[3])
            }))
        } else {
            badge = chestMaps.isEmpty ? nil : MaterialProgressBadge(maps: chestMaps)
        }
        return link(title, detail: combined(combined(method, context, row[4]), access, condition),
                    route: Route(id: row[0]), minHeight: minHeight, progressBadge: badge,
                    monsterMarks: monsterDrop && showsOnceOnlyMark ? Catalog.monsterMarks(for: [row[0]]).intersection(.onceOnly) : [])
    }

    @ViewBuilder private func acquisitionSources(for item: Entry, showsMonsterDrops: Bool = true,
                                                 inlineAccessoryRecipes: [String]? = nil) -> some View {
        let allSources = acquisitionRecords(for: item, showsMonsterDrops: showsMonsterDrops)
        let recipes: [Entry] = inlineAccessoryRecipes.map { linked in
            let sourceIDs = allSources.filter { $0[2] == "制作" || $0[2] == "强化" }.map { $0[0] }
            return Set(linked + sourceIDs).sorted().compactMap { book.get($0) }.filter { $0.kind == "配方" }
        } ?? []
        let expandedIDs = Set(recipes.map(\.id))
        let sources = allSources.filter { !expandedIDs.contains($0[0]) }
        let hasGuideFields = inlineAccessoryRecipes != nil && item.kind == "饰品"
            && ["主要取得方式", "制作费用"].contains { !item.value($0).isEmpty }
        let description = item.value("取得方式与前身")
        let rewardQuests = WalkthroughContent.rewardQuestsByItem[item.name] ?? []
        let confirmedQuests = item.kind == "物品" && !rewardQuests.isEmpty && book.query(
            "select id from entry where kind='物品' and name=? limit 2", [item.name]
        ).map(\.first) == [item.id] ? rewardQuests : []
        let mentionsShop = description.contains("商店") || description.contains("购买")
        let showDescription = !description.isEmpty
            && (allSources.isEmpty || (mentionsShop && !allSources.contains { $0[5] == "0" && !$0[3].isEmpty }))
        if !sources.isEmpty || !confirmedQuests.isEmpty || showDescription || !recipes.isEmpty || hasGuideFields {
            card("获取来源", id: "来源") {
                if showDescription {
                    Text(QuestReferences.text(description)).font(CodexType.body).fixedSize(horizontal: false, vertical: true)
                }
                if hasGuideFields { fields(item, keys: ["主要取得方式", "制作费用"]) }
                records(sources) { acquisitionLink($0) }
                records(recipes) { recipe in
                    link(recipe.name, detail: "", route: Route(id: recipe.id), minHeight: 44,
                         progressBadge: MaterialProgressBadge(recipe: recipe.id))
                    recipeCards(recipe)
                }
                records(confirmedQuests) { quest in
                    let conditions = quest.itemRewards.contains { $0.name == item.name } ? "" :
                        quest.additionalRewards.filter { $0.items.contains { $0.name == item.name } }
                            .map(\.condition).joined(separator: " / ")
                    Button { openQuest(quest.id) } label: {
                        rowLabel(quest.title, detail: combined("支线任务奖励", quest.acceptance.city ?? "", conditions),
                                 minHeight: 52)
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var accessory: some View {
        let hasGuide = entry.kind == "饰品"
        let gameID = hasGuide ? Catalog.accessoryGameID(entry.id) : entry.id
        let accessoryLinks = links
        let gameLinks = gameID.map { $0 == entry.id ? accessoryLinks : book.links($0) } ?? []
        let guideEffects = accessoryLinks.filter { $0[2] == "效果" }
        let effects = guideEffects.isEmpty ? gameLinks.filter { $0[3] == "特殊效果" } : guideEffects
        accessoryStatCards(gameID: gameID)
        let additionalEffects = entry.value("附加效果")
        if hasGuide, !additionalEffects.isEmpty, additionalEffects != "无额外效果" {
            CodexMetric(title: "附加效果", value: additionalEffects, accent: true)
        }
        if !hasGuide, !entry.value("说明").isEmpty {
            Text(QuestReferences.text(entry.value("说明"))).font(CodexType.body).foregroundStyle(Palette.secondaryInk)
        }
        accessoryRequestCard(gameID: gameID)
        if hasGuide || !effects.isEmpty {
            card(hasGuide ? "" : "详细效果", id: "详细效果") {
                if hasGuide {
                    DisclosureGroup("详细效果") {
                        fields(entry, keys: ["效果解释", "物理攻击", "术法攻击", "物理防御", "术法防御"])
                    }.font(CodexType.small)
                }
                records(effects) { row in
                    link(row[1], detail: row[2] == "效果" ? row[3] : "", route: Route(id: row[0]))
                }
            }
        }
        let recipeIDs = (accessoryLinks + gameLinks).filter {
            ($0[3] == "获得物品" && $0[4] == "in") || $0[3] == "重制版对应配方"
        }.map { $0[0] }
        acquisitionSources(for: entry, inlineAccessoryRecipes: recipeIDs)
        if hasGuide {
            card("搭配建议", id: "搭配") {
                let advice = entry.value("佩戴建议")
                Text(advice.isEmpty ? "暂无已确认的搭配建议" : advice).foregroundStyle(Palette.secondaryInk)
            }
        }
        if let gameID {
            sharedRareMaterials(for: gameID)
            dismantleProducts(for: gameID)
        }
    }

    @ViewBuilder private func accessoryRequestCard(gameID: String?) -> some View {
        let candidates = AccessoryRequests.candidates(for: gameID, guide: entry, members: latestAccessoryRequestMembers)
        if !candidates.isEmpty {
            card("队友索取", id: "队友索取", icon: "person.2") {
                records(candidates, compact: true) { candidate in
                    HStack(spacing: 8) {
                        CharacterPortrait(entryID: CharacterPortrait.guideID(named: candidate.name), size: 36)
                        Text(candidate.name).font(CodexType.body.weight(.semibold))
                        Spacer(minLength: 8)
                        CodexBadge(title: candidate.specified ? "指定" : "可能", tone: candidate.specified ? .gold : .plain)
                            .fixedSize()
                    }
                    .frame(minHeight: 44)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private func accessoryStatCards(gameID: String?) -> some View {
        if let stats = gameID.flatMap({ Catalog.accessoryStats[$0] }) {
            if !stats.isEmpty {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top),
                                    count: metricTextSize.isAccessibilitySize ? 1 : 2)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(stats) { stat in
                        CodexMetric(title: stat.title, value: stat.value)
                    }
                }
                .id("属性")
            }
        } else {
            let bonus = entry.value("基础加成")
            if !bonus.isEmpty, bonus != "无基础属性加成" {
                CodexMetric(title: "属性加成", value: bonus).id("属性")
            }
        }
    }

    @ViewBuilder private func sharedRareMaterials(for equipmentID: String) -> some View {
        if Catalog.equipmentLimit(equipmentID) != nil {
            let matches = book.query("""
                with materials(id) as (
                    select distinct cost.b
                    from edge output join edge cost on cost.a=output.a and cost.label='消耗材料'
                    where output.b=?1 and output.label='获得物品'
                )
                select distinct material.id,material.name,product.id,product.name
                from materials
                join entry material on material.id=materials.id
                join edge cost on cost.b=material.id and cost.label='消耗材料'
                join edge output on output.a=cost.a and output.label='获得物品'
                join entry product on product.id=output.b
                where product.id<>?1 and cast(substr(product.id,6) as integer) >> 16 = 127
                order by material.name,product.name,product.id
                """, [equipmentID]).filter { row in
                    guard let limit = Catalog.materialPlaythroughLimits[row[0]], limit <= 2,
                          let product = catalog.entry(for: row[2]) else { return false }
                    let module = Module.forEntry(product)
                    return module == .weapon || module == .accessory
                }
            if !matches.isEmpty {
                let groups = Dictionary(grouping: matches, by: { $0[0] })
                card("共用稀有素材的装备", id: "共用稀有素材") {
                    ForEach(groups.keys.sorted(), id: \.self) { materialID in
                        if let rows = groups[materialID], let first = rows.first {
                            link(first[1], detail: "", route: Route(id: materialID), minHeight: 44,
                                 progressBadge: MaterialProgressBadge(item: materialID))
                            records(rows, compact: true) { row in
                                link(row[3], detail: "制作需要", route: Route(id: row[2]), minHeight: 44)
                            }
                            .padding(.leading, 12)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func dismantleProducts(for equipmentID: String) -> some View {
        let materials = book.query("""
            select e.id,e.name,coalesce(d.amount,'')
            from edge g join entry e on e.id=g.b left join relation_detail d using(a,b,label)
            where g.a=? and g.label='装备拆解'
            order by e.name,e.id
            """, [equipmentID])
        if !materials.isEmpty {
            card("拆解产物", id: "拆解产物") {
                RecordList(rows: materials, compact: true, paginated: false, eagerRows: usesFixedSectionLayout) { row in
                    link(row[1], detail: "", route: Route(id: row[0]), minHeight: 44,
                         quantityTag: row[2].isEmpty ? nil : quantity(row[2]))
                }
            }
        }
    }

    @ViewBuilder private func map(viewportHeight: CGFloat) -> some View {
        if entry.kind == "地区" {
            if let guide = RegionGuideMaps.pages[entry.name], !guide.isEmpty {
                card("大地图", id: "地区总览") {
                    RegionGuideGallery(region: entry.name, pages: guide).id(entry.id)
                }
            }
            ebookMapNotes
            let submaps = catalog.regionMaps(named: entry.name)
            if !submaps.isEmpty {
                card("子地图", id: "子地图") {
                    records(submaps, compact: true) { map in
                        link(map.name, detail: "", route: Route(id: map.id), minHeight: 44)
                    }
                }
            }
        } else {
            if let region = catalog.regionName(forSubmap: entry.id),
               let pages = RegionGuideMaps.pages[region], !pages.isEmpty {
                submapRegionGuide(region, pages: pages)
            }
            let marker = mapSelection ?? point
            let sources = catalog.mapSources(for: entry)
            if sources.materials.isEmpty && sources.monsters.isEmpty && sources.chests.isEmpty {
                mapCard(marker: marker)
                mapLists(sources, marker: marker)
            } else {
                let compact = viewportHeight < 420 || metricTextSize.isAccessibilitySize
                let heightLimit = max(1, min(viewportHeight * 0.38, viewportHeight - 108))
                Section {
                    mapLists(sources, marker: marker)
                } header: {
                    mapCard(marker: marker, heightLimit: heightLimit, compact: compact)
                        .padding(.bottom, 6)
                        .background(Palette.paper)
                }
            }
        }
    }

    private func submapRegionGuide(_ region: String, pages: [RegionGuideMaps.Page]) -> some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expandedRegionGuideID == entry.id },
            set: { expandedRegionGuideID = $0 ? entry.id : nil }
        )) {
            if expandedRegionGuideID == entry.id {
                RegionGuideGallery(region: region, pages: pages)
                    .padding(.vertical, 8)
            }
        } label: {
            Label(expandedRegionGuideID == entry.id ? "收起大地图" : "查看大地图", systemImage: "map")
                .font(CodexType.title)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .padding(.horizontal, 12)
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .codexOutline(radius: 12)
        .accessibilityIdentifier("submap-region-guide")
        .id("地区大地图")
    }

    private func mapCard(marker: String, heightLimit: CGFloat? = nil, compact: Bool = false) -> some View {
        card(compact ? "" : "区域地图", id: "底图") {
            AtlasMap(code: entry.number, highlighted: state.mapGroup?.markers ?? [],
                     highlightPulse: mapHighlightPulse, heightLimit: heightLimit,
                     allowsFiltering: true, selection: Binding(get: { marker }, set: selectMapMarker))
        }
    }

    private func selectMapMarker(_ marker: String) {
        mapHighlightPulse = nil
        state.mapGroup = nil
        state.mapSelection = marker
    }

    private func highlightMapSource(id: String, markers: Set<String>, selectedMarker: String = "") {
        WikiHaptics.selection()
        mapHighlightPulse = .now
        guard state.mapGroup?.id != id else { return }
        var updated = state
        updated.mapSelection = selectedMarker
        updated.mapGroup = MapGroupSelection(id: id, markers: markers)
        state = updated
    }

    @ViewBuilder private var ebookMapNotes: some View {
        if let reference = EbookReference.bundled {
            let ids = Set(entry.kind == "子地图" ? WikiMapIndex.shared.codes(for: entry.number).map { "map:" + $0 } : [entry.id])
            let openings = reference.openings.filter { !ids.isDisjoint(with: $0.mapIDs) }
            let bonuses = reference.digBonuses.filter { !ids.isDisjoint(with: $0.mapIDs) }
            if !openings.isEmpty {
                card("开放条件", id: "地图开放条件") {
                    ForEach(openings) { row in
                        EbookOpeningRow(row: row)
                    }
                }
            }
            if !bonuses.isEmpty {
                card("挖掘机器人加成", id: "地图挖掘加成") {
                    ForEach(bonuses) { row in
                        EbookDigBonusRow(row: row)
                    }
                    Text("采集上限 +1，并补满采集次数。")
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
            }
        }
    }

    @ViewBuilder private func mapLists(_ sources: MapSources, marker: String) -> some View {
        let codes = WikiMapIndex.shared.codes(for: entry.number)
        let notes = codes.compactMap { MaterialProgressRules.mapPassageNotes[$0] }
        if !notes.isEmpty {
            card("通路", id: "地图通路") {
                ForEach(Array(Set(notes)).sorted(), id: \.self) { note in
                    Text(QuestReferences.text(note)).font(CodexType.body)
                }
            }
        }
        ebookMapNotes
        if !marker.isEmpty {
            let mapIDs = WikiMapIndex.shared.idsJSON(for: entry.number)
            let place = book.query("""
                select label,point,type from marker where map in (select value from json_each(?)) and marker=? limit 1
                """, [mapIDs, marker]).first
            if let place, !["enemy", "dig", "chest"].contains(place[2]) {
                card(combined("点位 " + place[1], place[0]), id: "点位") {
                    records(book.query("""
                        select distinct e.id,e.name from point p join entry e on e.id=p.entry
                        where p.map in (select value from json_each(?)) and p.marker=? order by e.kind,e.name
                        """, [mapIDs, marker])) { row in
                        link(row[1], detail: "", route: Route(id: row[0]))
                    }
                }
            }
        }
        if GatheringRates.bundled?.configurations(map: entry.number, marker: marker).isEmpty == false {
            card("选中采集点的产出概率", id: "采集概率") {
                gatheringRates(map: entry.number, marker: marker)
            }
        }
        if !sources.chests.isEmpty {
            card("宝箱", id: "地图宝箱") {
                RecordList(rows: sources.chests, compact: true, paginated: false) { chest in
                    mapChestRow(chest, selected: marker == chest.id)
                }
            }
        }
        if !sources.materials.isEmpty {
            card("采集素材", id: "地图采集") { mapSourceRows(sources.materials) }
        }
        if !sources.monsters.isEmpty {
            card("区域怪物", id: "地图敌人") { mapSourceRows(sources.monsters) }
        }
    }

    @ViewBuilder private func gatheringRates(map: String, marker: String, item: String? = nil) -> some View {
        if let data = GatheringRates.bundled {
            let configurations = data.configurations(map: map, marker: marker).filter { configuration in
                item == nil || configuration.outcomes.contains { $0.id == item }
            }
            ForEach(configurations, id: \.table) { configuration in
                VStack(alignment: .leading, spacing: 7) {
                    Text(configuration.method
                         + (configuration.treasure ? " · 按小挖君藏宝技能" : " · 单轮基础概率"))
                        .font(CodexType.small.weight(.semibold)).foregroundStyle(Palette.secondaryInk)
                    ForEach(configuration.outcomes.filter { item == nil || $0.id == item }) { outcome in
                        if !outcome.id.isEmpty, outcome.id != "item:money", item == nil {
                            link(outcome.name, detail: configuration.caption(for: outcome, levels: data.treasureLevels),
                                 route: Route(id: outcome.id), minHeight: 44)
                        } else {
                            VStack(alignment: .leading, spacing: 3) {
                                if item == nil { Text(outcome.name).font(CodexType.body) }
                                Text(configuration.caption(for: outcome, levels: data.treasureLevels))
                                    .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                            }
                        }
                    }
                    if !configuration.treasure {
                        Text("未计入小挖君的稀有概率加成。")
                            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                    }
                }
            }
        }
    }

    private func mapChestRow(_ chest: MapChest, selected: Bool) -> some View {
        let rewards = chest.rewards.map { reward -> String in
            if reward.id == "item:money", let gold = Int(reward.amount) {
                return gold.formatted() + " 金"
            }
            let amount = quantity(reward.amount)
            let name = reward.name + MaterialStock.suffix(item: reward.id, inventory: latestMaterialInventory)
            return amount.isEmpty ? name : name + "\u{00A0}" + amount
        }
        var rewardText = AttributedString()
        for (index, reward) in chest.rewards.enumerated() {
            if index > 0 { rewardText += AttributedString("、") }
            if let accent = Palette.referenceAccent(reward.id) {
                var name = AttributedString(reward.name)
                name.foregroundColor = accent
                rewardText += name
                rewardText += AttributedString(rewards[index].dropFirst(reward.name.count))
            } else {
                rewardText += AttributedString(rewards[index])
            }
        }
        return Button {
            highlightMapSource(id: chest.id, markers: [chest.id], selectedMarker: chest.id)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "square.fill")
                    .font(CodexType.small)
                    .foregroundStyle(Palette.gold)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chest.number.isEmpty ? "宝箱" : "宝箱 " + chest.number)
                        .font(CodexType.body.weight(.semibold)).foregroundStyle(Palette.blue)
                    Text(rewards.isEmpty ? AttributedString("-") : rewardText)
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                        .accessibilityLabel(rewards.isEmpty ? "奖励待核实" : rewards.joined(separator: "、"))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? Palette.selection : .clear, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func mapSourceRows(_ rows: [MapSourceRow]) -> some View {
        RecordList(rows: rows, compact: true, paginated: false) { row in
            let selected = state.mapGroup?.id == row.id
            let highlight = {
                highlightMapSource(id: row.id, markers: row.markers)
            }
            let label = HStack(spacing: 8) {
                if row.isMonster {
                    MonsterPortrait(config: row.route.id, size: 32)
                }
                ReferenceItemTitle(title: row.name, id: row.route.id, fallback: Palette.blue)
                    .font(CodexType.body.weight(.semibold))
                if row.isMonster {
                    MonsterMarkBadges(marks: row.marks)
                } else {
                    MaterialLimitBadge(item: row.route.id)
                    MaterialProgressBadge(source: row.route.id, map: entry.number, markers: row.markers)
                }
                if row.isRare {
                    Spacer(minLength: 4)
                    CodexBadge(title: "稀有怪", tone: .gold)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(Palette.blue)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(selected ? Palette.selection : .clear, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])

            label
                .gesture(
                    TapGesture().onEnded { highlight() }
                        .simultaneously(with: TapGesture(count: 2).onEnded { open(row.route) })
                )
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, highlight)
                .accessibilityAction(named: Text(row.isMonster ? "查看怪物详情" : "查看素材详情")) {
                    open(row.route)
                }
        }
    }

    @ViewBuilder private var guildTask: some View {
        let references = book.query("""
            select e.id, e.name, g.label, coalesce(d.amount,'')
            from edge g join entry e on e.id=g.b
            left join relation_detail d on (g.a,g.b,g.label)=(d.a,d.b,d.label)
            where g.a=? order by g.label,e.name,e.id
            """, [entry.id]).map(TaskReference.init)
        let conditions = references.filter {
            ["需要持有", "前置凭证任务", "主线开放条件", "所属公会"].contains($0.relationship)
        }
        let rewards = references.filter { $0.relationship == "领取奖励" }
        let locations = references.filter { $0.relationship == "目标怪物关联地图" }
        let followUps = references.filter { $0.relationship == "领取凭证后可衔接的任务" }
        let monsters = references.filter { $0.relationship == "讨伐目标配置" }
        let targets = references.filter {
            !["需要持有", "前置凭证任务", "主线开放条件", "所属公会", "领取奖励",
              "目标怪物关联地图", "领取凭证后可衔接的任务", "讨伐目标配置"].contains($0.relationship)
        }

        card("完成要求", id: "任务目标", icon: "checklist") {
            catalog.guildObjectiveText(entry.value("完成要求"), taskID: entry.id)
                .font(CodexType.body)
                .fixedSize(horizontal: false, vertical: true)
            fields(entry, keys: ["隐藏目标补全"])
            GuildRecruitOptions(taskID: entry.id, progress: guildSaveProgress, save: materialSaveProgress,
                                catalog: catalog, open: open)
        }
        card("开放条件", id: "任务条件", icon: "lock.open") {
            fields(entry, keys: ["等级凭证"])
            if !conditions.contains(where: { $0.relationship == "主线开放条件" }) {
                fields(entry, keys: ["主线开放"])
            }
            taskLinks(conditions)
        }
        card("任务奖励", id: "任务奖励", icon: "gift") {
            fields(entry, keys: ["奖金"])
            taskLinks(rewards)
        }
        if !monsters.isEmpty {
            card("目标怪物", id: "目标怪物", icon: "pawprint") {
                monsterSources(monsters.map { [$0.id, $0.name] }, insideCard: true)
            }
        }
        if !targets.isEmpty {
            card("关联目标", id: "关联目标") {
                taskLinks(targets)
            }
        }
        if !locations.isEmpty {
            card("目标怪物关联地图", id: "任务地点") {
                taskLinks(locations)
            }
        }
        if !followUps.isEmpty {
            card("领取凭证后可衔接的任务", id: "后续任务") {
                taskLinks(followUps)
            }
        }
    }

    private func taskLinks(_ references: [TaskReference]) -> some View {
        records(references) { reference in
            link(reference.name, detail: reference.subtitle, route: Route(id: reference.id))
        }
    }

    private struct TaskReference {
        let id, name, relationship, amount: String

        init(_ row: [String]) {
            (id, name, relationship, amount) = (row[0], row[1], row[2], row[3])
        }

        var subtitle: String {
            switch relationship {
            case "目标怪物关联地图":
                return ""
            case "领取奖励":
                return amount.isEmpty ? "" : "×" + amount
            default:
                return combined(relationship, amount.isEmpty ? "" : "×" + amount)
            }
        }
    }

    @ViewBuilder private var careerCards: some View {
        if entry.kind == "固定职业" {
            card("固定职业", id: "职业固定") {
                fields(entry, keys: ["固定效果", "限定人物", "取得方式", "战斗中切换持握"])
            }
        } else {
            card("转职条件", id: "职业转职") {
                fields(entry, keys: ["类别", "阶位", "基础属性门槛"])
                let skillRequirements = entry.value("技能与熟练关系")
                if !skillRequirements.isEmpty, !skillRequirements.hasPrefix("无额外门槛") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("技能与熟练关系")
                            .font(CodexType.small.weight(.semibold))
                            .foregroundStyle(Palette.secondaryInk)
                        Text(skillRequirements)
                            .font(CodexType.body)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            ForEach(catalog.careerTiers(for: entry.id)) { tier in
                let level = tier.value("内部等级")
                let title = level == "基础" ? "基础" : level + "级"
                card(title, id: tier.id) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("属性加成").font(CodexType.small.weight(.semibold))
                            .foregroundStyle(Palette.secondaryInk)
                        Text(tier.value("该档职业效果")).font(CodexType.body)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(level == "基础" ? "转入门槛" : "晋级条件")
                            .font(CodexType.small.weight(.semibold))
                            .foregroundStyle(Palette.secondaryInk)
                        Text(tier.value("该档门槛（另需总览条件）")).font(CodexType.body)
                    }
                }
            }
        }
    }

    @ViewBuilder private func characterCards(_ character: EbookReference.Character) -> some View {
        RouteRankCard(name: character.title, rank: materialSaveProgress?.guildTasks?.battleRank)
        ForEach(character.sections) { section in
            card(section.title, id: "人物-" + section.id) {
                CharacterProfileFields(section: section, catalog: catalog, open: open)
            }
        }
    }

    @ViewBuilder private var blueArtDataCards: some View {
        let skills = catalog.blueArtsInGuideOrder
        let categories = Dictionary(grouping: skills, by: \.category)
        if BlueArtLearning.bundled.isEmpty {
            ContentUnavailableView("习得数据无法读取", systemImage: "book.closed")
        } else {
            card("数据范围", id: "青天技数据范围") {
                let forms = BlueArtLearning.bundled.filter(\.weaponArt).count
                Text("\(skills.count) 个青天技条目 · \(forms) 条武器与盾牌配置")
                    .font(CodexType.body.weight(.semibold))
                Text("武器技按装备形态列出。两项熟练度同时列出时须分别达标。剧情授予时机沿用图鉴资料。")
                    .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
            let order = skills.map(\.category).reduce(into: [String]()) { unique, category in
                if !unique.contains(category) { unique.append(category) }
            }
            ForEach(order, id: \.self) { category in
                card(category, id: "青天技数据-" + category) {
                    RecordList(rows: categories[category, default: []], compact: true, paginated: false) { skill in
                        VStack(alignment: .leading, spacing: 5) {
                            link(skill.title, detail: "", route: Route(id: skill.entryID), minHeight: 44)
                            blueArtLearningDetails(skill)
                        }
                        .padding(.bottom, 8)
                    }
                }
            }
        }
    }

    @ViewBuilder private func blueArtLearningDetails(_ skill: EbookReference.BlueArt) -> some View {
        let rules = BlueArtLearning.byGuideID[skill.id, default: []]
        let usesNativeWeaponRules = rules.contains(where: \.weaponArt)
        if !usesNativeWeaponRules {
            blueArtFields([
                ("对应人物", skill.character),
                ("对应武器", skill.weapon),
                ("习得条件", skill.learning)
            ])
        }
        ForEach(rules) { rule in
            let description = rule.equipmentRule
            if !description.isEmpty {
                Text(description).font(CodexType.small)
            }
        }
    }

    @ViewBuilder private func blueArtCards(_ skill: EbookReference.BlueArt) -> some View {
        card("技能信息", id: "青天技信息") {
            blueArtFields([
                ("类别", skill.category),
                ("施放对象", skill.target),
                ("属性", skill.attribute),
                ("AP 消耗", skill.ap.map(String.init))
            ])
        }
        if BlueArtLearning.byGuideID[skill.id] != nil || skill.character != nil || skill.weapon != nil || skill.learning != nil {
            card("习得方式", id: "青天技习得") {
                blueArtLearningDetails(skill)
            }
        }
        card("释放条件", id: "青天技释放") {
            blueArtFields([
                ("队长要求", skill.leader),
                ("整体士气", skill.globalMorale.map { "约 \($0)% 以上" }),
                ("小队士气", skill.unitMorale.map { "约 \($0)% 以上" }),
                ("对峙状态", skill.engagement),
                ("其他要求", skill.other)
            ])
        }
    }

    private func blueArtFields(_ fields: [(label: String, value: String?)]) -> some View {
        ForEach(Array(fields.enumerated()), id: \.offset) { item in
            if let value = item.element.value {
                LabeledContent(item.element.label) {
                    if item.element.label == "对应武器" {
                        Palette.weaponReferenceText(value)
                    } else {
                        Text(QuestReferences.text(value))
                    }
                }
                .font(CodexType.body)
            }
        }
    }

    @ViewBuilder private func arcanaCards(_ spell: EbookReference.Arcana) -> some View {
        card("队伍人数", id: "禁咒人数") {
            Text(spell.participants).font(CodexType.body)
        }
        card("队长", id: "禁咒队长") {
            Text(spell.leader).font(CodexType.body)
        }
        card("队员", id: "禁咒队员") {
            Text(spell.members).font(CodexType.body)
        }
    }

    @ViewBuilder private func formationCards(_ formation: EbookReference.Formation) -> some View {
        if !formation.subtitle.isEmpty {
            card(formation.grid.isEmpty ? "进化阵型" : "英文名称", id: "阵型名称") {
                Text(formation.subtitle).font(CodexType.body)
            }
        }
        if !formation.grid.isEmpty {
            card("站位", id: "阵型站位") {
                VStack(spacing: 4) {
                    ForEach(Array(formation.grid.enumerated()), id: \.offset) { row in
                        HStack(spacing: 4) {
                            ForEach(Array(row.element.enumerated()), id: \.offset) { slot in
                                Text(slot.element.isEmpty ? " " : slot.element)
                                    .font(CodexType.number)
                                    .frame(maxWidth: 32, minHeight: 30)
                                    .background(slot.element.isEmpty ? Palette.sidebar : Palette.selection,
                                                in: .rect(cornerRadius: 5))
                                    .accessibilityHidden(slot.element.isEmpty)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        if !formation.requirements.isEmpty {
            card("升阶条件", id: "阵型升阶") {
                ForEach(Array(formation.requirements.enumerated()), id: \.offset) { requirement in
                    Text(QuestReferences.text(requirement.element)).font(CodexType.body)
                }
            }
        }
        if formation.stats.contains(where: { !$0.values.isEmpty }) {
            card("各站位属性", id: "阵型属性") {
                ForEach(formation.stats.filter { !$0.values.isEmpty }) { position in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("位置 \(position.position)").font(CodexType.title)
                        formationEffects(position.values)
                    }
                }
            }
        }
        if !formation.effects.isEmpty {
            card("效果", id: "阵型效果") {
                formationEffects(formation.effects)
                if formation.grid.isEmpty {
                    Text("如 23 110% 表示位置 2、3 的该属性为 110%。")
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
            }
        }
    }

    private func formationEffects(_ effects: [EbookReference.Formation.Effect]) -> some View {
        ForEach(Array(effects.enumerated()), id: \.offset) { item in
            LabeledContent(item.element.label, value: item.element.value)
                .font(CodexType.body)
        }
    }

    @ViewBuilder private var relatedArticle: some View {
        if entry.kind == "配方" {
            recipeCards(entry)
        } else {
            if entry.kind == "盾牌" { equipmentSpecialEffects }
            card(entry.kind, id: "记录") {
                fields(entry, keys: entry.fields.compactMap(\.first).filter {
                    !["说明", "来源链接"].contains($0)
                        && !(entry.kind == "盾牌" && $0 == "附加效果" && EquipmentSpecialEffects.additional[entry.id] != nil)
                })
                records(links.filter { !$0[3].hasPrefix("材料 ×") }) { row in
                    link(row[1], detail: row[3], route: Route(id: row[0]))
                }
            }
        }
    }

    @ViewBuilder private var shop: some View {
        let access = MaterialProgressRules.shopAccess[entry.id]
        let offers = ShopDirectory.offersByShop[entry.id, default: []].filter {
            !shopPurchasableOnly || $0.canPurchase(in: materialSaveProgress)
        }
        let city = entry.value("城市")
        card("位置与开放条件", id: "商店位置", icon: "map") {
            let cityLink = links.first { $0[3] == "所在城市" }
            if let cityLink {
                link(cityLink[1], detail: "所在城市", route: Route(id: cityLink[0]), minHeight: 44)
            } else if !city.isEmpty {
                LabeledContent("城市", value: city).font(CodexType.body)
            }
            if let sites = access?.sites, !sites.isEmpty {
                ForEach(Array(sites.enumerated()), id: \.offset) { _, site in
                    if let location = book.get("map:" + site.map) {
                        let closure = site.beforeStory.map {
                            MaterialProgressRules.shopStoryMilestone($0).map { $0 + "后关闭" } ?? "随主线进度关闭"
                        } ?? ""
                        link(location.name, detail: combined("子地图", closure),
                             route: Route(id: location.id), minHeight: 44)
                    }
                }
            }
            shopAccessRow
        }
        shopOffers("普通商品", offers: offers.filter { !$0.requiresTrade })
        shopOffers("交易解锁商品", offers: offers.filter(\.requiresTrade))
        if offers.isEmpty {
            card("商品", id: "商店商品") {
                Text(shopPurchasableOnly ? "当前存档暂无可确认购买的商品" : "暂无已收录商品")
                    .font(CodexType.body).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    @ViewBuilder private func shopOffers(_ title: String, offers: [ShopDirectory.Offer]) -> some View {
        if !offers.isEmpty {
            let matching = offers.filter { $0.matches(shopSearchTerm) }
            let remaining = offers.filter { !$0.matches(shopSearchTerm) }
            card(title, id: title) {
                RecordList(rows: matching + remaining, compact: true, paginated: false, eagerRows: usesFixedSectionLayout) { offer in
                    let condition = offer.requiresTrade
                        ? combined(offer.tradeRequirements, "交易点状态未确认")
                        : MaterialProgressRules.shopCondition(shop: entry.id, items: [offer.itemID])
                    link(offer.name, detail: combined(offer.price.map { $0.formatted() + " 金" } ?? "价格未收录", condition),
                         route: Route(id: offer.itemID), minHeight: 44,
                         progressBadge: MaterialProgressBadge(shop: entry.id,
                            items: offer.requiresTrade ? [] : [offer.itemID], requiresTradePoints: offer.requiresTrade))
                    .padding(.horizontal, WikiPaneStyle.sidebarInset)
                    .wikiSidebarCard(selected: offer.matches(shopSearchTerm),
                                     fill: offer.matches(shopSearchTerm) ? Palette.selection : Palette.card)
                }
            }
        }
    }

    @ViewBuilder private var shopAccessRow: some View {
        let access = MaterialProgressRules.shopAccess[entry.id]
        let detail = access?.condition ?? MaterialProgressRules.shopAccessDescription(shop: entry.id, city: entry.value("城市"))
        let badge = MaterialProgressBadge(shop: entry.id, items: [])
        if let quest = access?.questID {
            Button { openQuest(quest) } label: {
                rowLabel("开放条件", detail: detail, minHeight: 44, progressBadge: badge)
            }
            .buttonStyle(.plain)
        } else {
            rowLabel("开放条件", detail: detail.isEmpty ? "商店位置与开放条件未确认" : detail,
                     isLink: false, minHeight: 44, progressBadge: badge)
        }
    }

    @ViewBuilder private func recipeCards(_ recipe: Entry) -> some View {
        let outgoing = book.links(recipe.id).filter { $0[4] == "out" }
        let requirements = outgoing.filter { $0[3] == "需持有贵重物品" }
        let ingredients = outgoing.filter { $0[3].hasPrefix("材料 ×") }
        let drawings = Set(WeaponBlueprint.byBranch[recipe.id, default: []].map(\.id))
        let shoppingItems = book.query("""
            select e.id,e.name,g.label,coalesce(d.amount,'') from edge g join entry e on e.id=g.b
            left join relation_detail d using(a,b,label)
            where g.a=? and g.label in ('消耗材料','需持有贵重物品') order by e.name
            """, [recipe.id]).map { row in
                let required = row[2] == "需持有贵重物品" || drawings.contains(row[0])
                let n = Int(row[3])
                return ShoppingItem(id: row[0], name: row[1], quantity: required ? 1 : n ?? 0,
                                    unknown: !required && n == nil, prerequisite: required)
            }
        let rowHeight: CGFloat = 36
        if recipe.id == entry.id {
            let products = outgoing.filter { $0[3] == "获得物品" }
            let bases = outgoing.filter { $0[3] == "强化前装备" }
            if !products.isEmpty {
                card("成品", id: "配方成品") {
                    records(products) { row in
                        link(row[1], detail: "", route: Route(id: row[0]), minHeight: 44)
                    }
                    records(bases) { row in
                        link(row[1], detail: "强化前装备", route: Route(id: row[0]), minHeight: 44)
                    }
                }
            }
        }
        if !requirements.isEmpty {
            card("要求", id: "配方要求-" + recipe.id) {
                RecordList(rows: requirements, compact: true, minimumRowHeight: rowHeight) { row in
                    link(row[1], detail: "", route: Route(id: row[0]), minHeight: rowHeight,
                         progressBadge: MaterialProgressBadge(materials: [], requirements: [row[0]]))
                }
            }
        }
        if !ingredients.isEmpty {
            card("配方", id: recipe.id == entry.id ? "记录" : "配方材料-" + recipe.id, shoppingItems: shoppingItems) {
                RecordList(rows: ingredients, compact: true, minimumRowHeight: rowHeight) { row in
                    let amount = String(row[3].dropFirst("材料 ".count))
                    link(row[1], detail: "", route: Route(id: row[0]), minHeight: rowHeight, inlineAmount: amount,
                         progressBadge: MaterialProgressBadge(item: row[0]))
                }
            }
        }
    }

    private func card<Content: View>(_ title: String, id: String, icon: String? = nil, shoppingItems: [ShoppingItem] = [],
                                     @ViewBuilder content: @escaping () -> Content) -> some View {
        let contents = {
            articleCardContents(title, icon: icon, shoppingItems: shoppingItems, content: content)
        }
        return Group {
            if usesFixedSectionLayout {
                VStack(alignment: .leading, spacing: 8, content: contents)
            } else {
                LazyVStack(alignment: .leading, spacing: 8, content: contents)
            }
        }
        .wikiDetailCard()
        .id(id)
    }

    @ViewBuilder private func articleCardContents<Content: View>(
        _ title: String, icon: String?, shoppingItems: [ShoppingItem], @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if !title.isEmpty {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).foregroundStyle(Palette.gold).accessibilityHidden(true) }
                Text(title).font(CodexType.title).accessibilityAddTraits(.isHeader)
                if !shoppingItems.isEmpty { Spacer(); ShoppingAddButton(items: shoppingItems) }
            }
        }
        DeferredArticleContent(content: content)
    }

    private func metricPair(_ first: String, _ firstValue: String, _ second: String, _ secondValue: String) -> some View {
        let layout = metricTextSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            CodexMetric(title: first, value: firstValue.isEmpty ? "-" : firstValue)
            CodexMetric(title: second, value: secondValue.isEmpty ? "-" : secondValue, accent: true)
        }
    }

    private func splitNote(_ note: String) -> String {
        note.replacingOccurrences(
            of: #"分解判定阈值\s*\d+\s*[（(]保留原表[^）)]*[）)]"#,
            with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func chanceNote(_ value: String) -> String {
        guard let bracket = value.firstIndex(of: "（") else { return "" }
        let note = String(value[value.index(after: bracket)...])
            .trimmingCharacters(in: CharacterSet(charactersIn: "）"))
        return note == "随战斗击破计数变化" ? "" : note
    }

    private func shortChance(_ value: String) -> String {
        value.components(separatedBy: "（").first ?? value
    }

    private func records<Row, Content: View>(_ rows: [Row], compact: Bool = false, @ViewBuilder content: @escaping (Row) -> Content) -> some View {
        RecordList(rows: rows, compact: compact, eagerRows: usesFixedSectionLayout,
                   loadsMoreOnScroll: Module.forEntry(entry) != .material, content: content)
    }

    private func fields(_ item: Entry, keys: [String], showMissing: Bool = false) -> some View {
        ForEach(keys.enumerated().compactMap { index, key in keys.firstIndex(of: key) == index ? key : nil }, id: \.self) { key in
            let value = item.value(key)
            if showMissing || !value.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(key).foregroundStyle(Palette.secondaryInk)
                        Spacer(minLength: 12)
                        Text(QuestReferences.text(value.isEmpty ? "-" : value)).monospacedDigit().lineLimit(1).fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(key).foregroundStyle(Palette.secondaryInk)
                        Text(QuestReferences.text(value.isEmpty ? "-" : value)).monospacedDigit()
                    }
                }.font(.subheadline)
            }
        }
    }

    @ViewBuilder private func link(_ title: String, detail: String, route: Route, minHeight: CGFloat = 52,
                                   inlineAmount: String? = nil, quantityTag: String? = nil,
                                   detailPrefix: Text? = nil, progressBadge: MaterialProgressBadge? = nil,
                                   monsterMarks: MonsterMarks = []) -> some View {
        if let visible = catalog.visibleRoute(route) {
            Button { open(visible) } label: {
                HStack(spacing: 8) {
                    if visible.id.hasPrefix("monster:") {
                        MonsterPortrait(config: visible.id, size: 36)
                    }
                    rowLabel(title, detail: detail, minHeight: minHeight,
                             titleID: visible.id, inlineAmount: inlineAmount, quantityTag: quantityTag,
                             detailPrefix: detailPrefix, progressBadge: progressBadge, monsterMarks: monsterMarks)
                }
            }.buttonStyle(.plain)
                .accessibilityIdentifier("link-" + visible.id)
        } else {
            rowLabel(title, detail: detail, isLink: false, minHeight: minHeight,
                     titleID: route.id, inlineAmount: inlineAmount, quantityTag: quantityTag,
                     detailPrefix: detailPrefix, progressBadge: progressBadge, monsterMarks: monsterMarks)
        }
    }

    private func rowLabel(_ title: String, detail: String, isLink: Bool = true, minHeight: CGFloat = 52,
                          titleID: String? = nil, inlineAmount: String? = nil, quantityTag: String? = nil,
                          detailPrefix: Text? = nil, progressBadge: MaterialProgressBadge? = nil,
                          monsterMarks: MonsterMarks = []) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                let name = ReferenceItemTitle(title: title, id: titleID, fallback: isLink ? Palette.blue : Palette.ink)
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    if let quantityTag {
                        name.font(CodexType.body.weight(.semibold))
                        Text(quantityTag)
                            .font(CodexType.number)
                            .foregroundStyle(Palette.teal)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Palette.tealWash, in: .capsule)
                            .fixedSize()
                    } else if let inlineAmount {
                        name.font(CodexType.body.weight(.semibold))
                        Text(inlineAmount).font(CodexType.number)
                            .foregroundStyle(Palette.ink)
                            .fixedSize()
                    } else {
                        name.font(CodexType.body.weight(.semibold))
                    }
                    MaterialLimitBadge(item: titleID)
                    MonsterMarkBadges(marks: monsterMarks)
                    if let progressBadge { progressBadge }
                }
                if let detailPrefix {
                    let suffix = detail.isEmpty ? "" : " · " + detail
                    Text("\(detailPrefix)\(suffix)")
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk).monospacedDigit()
                } else if !detail.isEmpty {
                    Text(detail).font(CodexType.small).foregroundStyle(Palette.secondaryInk).monospacedDigit()
                }
            }
            Spacer(minLength: 4)
            if isLink {
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.blue).accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func quantity(_ amount: String) -> String { amount.isEmpty ? "" : "×" + amount }
}

private struct DeferredArticleContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

private struct RecordList<Row, Content: View>: View {
    let rows: [Row]
    let compact: Bool
    var paginated = true
    var minimumRowHeight: CGFloat? = nil
    var eagerRows = false
    var loadsMoreOnScroll = true
    @ViewBuilder let content: (Row) -> Content
    @State private var limit = 18

    var body: some View {
        if !rows.isEmpty {
            if eagerRows {
                VStack(alignment: .leading, spacing: compact ? 2 : 8) { visibleRows }
            } else {
                LazyVStack(alignment: .leading, spacing: compact ? 2 : 8) { visibleRows }
            }
        }
    }

    @ViewBuilder private var visibleRows: some View {
        ForEach(rows.indices.prefix(paginated ? limit : rows.count), id: \.self) { index in
            VStack(alignment: .leading, spacing: compact ? 2 : 8) {
                if index > 0 { Divider() }
                content(rows[index])
                    .frame(minHeight: minimumRowHeight ?? (compact ? 44 : 52), alignment: .leading)
            }
        }
        if paginated { MoreRowsButton(count: rows.count, limit: $limit, loadsOnScroll: loadsMoreOnScroll) }
    }
}

private struct GatheringRates: Decodable {
    struct Outcome: Decodable, Identifiable {
        let id, name: String
        let rates: [Double]
    }

    struct Configuration: Decodable {
        let method: String
        let treasure: Bool
        let outcomes: [Outcome]
        var table = ""

        private enum CodingKeys: String, CodingKey { case method, treasure, outcomes }

        func caption(for outcome: Outcome, levels: [String]) -> String {
            func percent(_ value: Double) -> String {
                (value / 100).formatted(.percent.precision(.fractionLength(0...2)))
            }
            if treasure {
                return zip(levels, outcome.rates).map { $0 + " " + percent($1) }.joined(separator: " · ")
            }
            guard let first = outcome.rates.first, let later = outcome.rates.last else { return "" }
            return first == later ? percent(first) : "首轮 " + percent(first) + " · 后续轮 " + percent(later)
        }
    }

    let points: [String: [String]]
    let tables: [String: Configuration]
    let treasureLevels: [String]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "gathering-rates", withExtension: "json", subdirectory: "Walkthrough"),
              let contents = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: contents)
    }()

    func configurations(map: String, marker: String) -> [Configuration] {
        guard marker.hasPrefix("dig:") else { return [] }
        let codes = WikiMapIndex.shared.codes(for: map, marker: marker)
        var seen = Set<String>()
        return codes.flatMap { points[$0 + "/" + marker, default: []] }.compactMap { key in
            guard seen.insert(key).inserted, var configuration = tables[key] else { return nil }
            configuration.table = key
            return configuration
        }
    }
}

extension Catalog {
    func guildObjectiveText(_ description: String, taskID: String) -> Text {
        let targets = guildCollection(in: [taskID], progress: nil)
        let objective = QuestReferences.text(description) { plain in
            var text = AttributedString(plain)
            for item in targets {
                var range = text.range(of: item.name)
                // Some commissions use a different translation for their single target.
                if range == nil, targets.count == 1, !plain.contains("\n"),
                   let prefix = plain.range(of: #"^获得[0-9]+[把个颗瓶]"#, options: .regularExpression),
                   prefix.upperBound < plain.endIndex {
                    range = text.range(of: String(plain[prefix.upperBound...]), options: .backwards)
                }
                if let range { text[range].foregroundColor = Palette.referenceAccent(item.id) ?? Palette.ink }
            }
            return text
        }
        return Text(objective)
    }
}


struct CharacterProfileFields: View {
    let section: EbookReference.Character.Section
    let catalog: Catalog
    let open: (Route) -> Void

    private static let aliases = [
        "青剑(盾)": "青之剑·盾", "青剑(魔)": "青之剑·魔", "青剑(极)": "青之剑·极",
        "踏鞴刀(盾)": "踏鞴刀·防", "黑杰克(防护)": "防护之黑杰克",
        "黑杰克(魔力)": "魔法之黑杰克", "黑杰克(极)": "高级之黑杰克",
        "顶级之律仗": "顶级之律杖", "神祖皇帝刀": "神祖皇帝之刀",
        "冰剑": "冰之剑", "黑曜石之剑": "黑曜之剑", "流星【极】": "流星·匠"
    ]

    var body: some View {
        ForEach(Array(section.fields.enumerated()), id: \.offset) { item in
            let field = item.element
            VStack(alignment: .leading, spacing: 4) {
                Text(field.label).font(CodexType.small.weight(.semibold)).foregroundStyle(Palette.secondaryInk)
                if field.label == "最终武器" || field.label == "专用武器" {
                    let lines = field.value.replacingOccurrences(of: "月下美人神祖皇帝仗", with: "月下美人、神祖皇帝之杖")
                        .components(separatedBy: .newlines)
                    ForEach(lines.indices, id: \.self) { index in
                        let parts = lines[index].components(separatedBy: "：")
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if parts.count > 1 { Text(parts[0] + "：") }
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach((parts.last ?? "").components(separatedBy: "、"), id: \.self) { name in
                                    weapon(name)
                                }
                            }
                        }
                    }
                } else {
                    let value = field.label.contains("武器") ? Palette.weaponReferenceText(field.value)
                        : Text(QuestReferences.text(field.value))
                    value.fixedSize(horizontal: false, vertical: true)
                }
            }.font(CodexType.body).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func weapon(_ name: String) -> some View {
        let key = Self.aliases[name] ?? name.replacingOccurrences(of: "(", with: "·")
            .replacingOccurrences(of: ")", with: "").replacingOccurrences(of: "【", with: "·")
            .replacingOccurrences(of: "】", with: "")
        if let id = name == "冰剑【V】" ? "item:8324561" : catalog.profileItems[key] {
            Button { open(Route(id: id)) } label: {
                HStack(spacing: 5) {
                    ReferenceItemTitle(title: name, id: id, fallback: Palette.blue)
                    Image(systemName: "chevron.right").font(CodexType.label).foregroundStyle(Palette.blue)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        } else {
            Text(name)
        }
    }
}


struct RouteRankCard: View {
    let name: String
    let rank: Int?

    private struct Record: Decodable {
        struct Option: Decodable {
            let identity: String
            let first, second: Int
        }
        let note: String
        let options: [Option]
    }

    private static let records: [String: Record] = {
        guard let url = Bundle.main.url(forResource: "route-br", withExtension: "json", subdirectory: "Walkthrough/Ebook"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Record].self, from: data)) ?? [:]
    }()

    var body: some View {
        if let record = Self.records[name] {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("路线询问 BR").font(CodexType.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let rank { Text("当前 BR \(rank)").foregroundStyle(Palette.secondaryInk) }
                }
                if !record.note.isEmpty { Text(record.note).foregroundStyle(Palette.secondaryInk) }
                if !record.options.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        GridRow {
                            if record.options.count > 1 { Text("入队身份") }
                            Text("第一次询问").frame(maxWidth: .infinity, alignment: .leading)
                            Text("第二次询问").frame(maxWidth: .infinity, alignment: .leading)
                        }.font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                        ForEach(record.options, id: \.identity) { option in
                            GridRow {
                                if record.options.count > 1 { Text(option.identity) }
                                threshold(option.first)
                                threshold(option.second)
                            }
                        }
                    }
                }
            }.font(CodexType.body).wikiDetailCard()
        }
    }

    private func threshold(_ value: Int) -> some View {
        Text("BR \(value)").monospacedDigit().bold()
            .foregroundStyle((rank ?? -1) >= value ? Palette.teal : Palette.ink)
    }
}
