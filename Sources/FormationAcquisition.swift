import SwiftUI

struct FormationAcquisition {
    struct Formation: Decodable, Identifiable {
        struct Tier: Decodable {
            let name: String
            let article: String?
        }

        let id: UInt32
        let name: String
        let parent: UInt32?
        let tiers: [Tier]
        let sources: [Source]
    }

    struct Source: Decodable, Identifiable {
        enum Kind: String, Decodable {
            case initial, guild, quest, chest

            var title: String {
                switch self {
                case .initial: "初始"
                case .guild: "公会任务"
                case .quest: "支线任务"
                case .chest: "宝箱"
                }
            }
        }

        let kind: Kind
        let id, title: String
        var map: String? = nil
        var marker: String? = nil
    }

    enum Availability: Int {
        case reward, available, locked, unknown, missed

        var title: String {
            switch self {
            case .reward: "可领取奖励"
            case .available: "当前可做"
            case .locked: "待解锁"
            case .unknown: "开放进度待确认"
            case .missed: "已错过"
            }
        }
    }

    struct Step: Identifiable {
        let source: Source
        let availability: Availability
        let story: Int
        var formations: Set<UInt32> = []
        var prerequisites: Set<String> = []
        var id: String { source.id }
    }

    struct RoutePlan {
        let steps: [Step]
        let unresolved: [Step]
    }

    static let formations: [Formation] = {
        guard let url = Bundle.main.url(forResource: "formation-acquisition", withExtension: "json",
                                        subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Formation].self, from: data)) ?? []
    }()

    static let byID = Dictionary(uniqueKeysWithValues: formations.map { ($0.id, $0) })
    static let quests = Dictionary(uniqueKeysWithValues: (WalkthroughContent.bundled?.quests ?? []).map { ($0.id, $0) })
    static let openings = Dictionary((EbookReference.bundled?.openings ?? []).flatMap { opening in
        opening.mapIDs.map { ($0, opening.condition) }
    }, uniquingKeysWith: { first, _ in first })
    private static let questsByTitle = Dictionary(quests.values.map { ($0.title, $0) }, uniquingKeysWith: { first, _ in first })

    let save: TeammateSave?
    private var guild: GuildBookGuide { .bundled }
    private var progress: GuildTaskSave.Progress? { save?.guildTasks }

    func owns(_ formation: Formation) -> Bool {
        (save?.progress.inventory?[formation.id] ?? 0) > 0 ||
            formation.sources.contains { $0.kind == .guild && progress?.claimed.contains($0.id) == true }
    }

    func chain(for formation: Formation) -> [Formation] {
        var result: [Formation] = []
        var seen: Set<UInt32> = [formation.id]
        var parent = formation.parent
        while let id = parent, seen.insert(id).inserted, let record = Self.byID[id] {
            result.append(record)
            parent = record.parent
        }
        return result.reversed()
    }

    static func openingCondition(for map: String) -> String? {
        let code = map.split(separator: ":").last ?? ""
        let area = String(code.prefix { $0 != "_" })
        return openings[map] ?? openings["area:" + area]
    }

    private func check(_ source: Source) -> (Availability, Int) {
        switch source.kind {
        case .initial: return (.available, 0)
        case .guild:
            guard let task = guild.tasks[source.id] else { return (.unknown, Int.max) }
            if progress?.claimed.contains(task.id) == true { return (.reward, task.storyThreshold) }
            if progress?.locked.contains(task.id) == true || (save?.progress.story ?? 0) < task.storyThreshold {
                return (.locked, task.storyThreshold)
            }
            guard let progress else { return (.unknown, task.storyThreshold) }
            return (progress.objectives[task.id]?.remaining == 0 ? .reward : .available, task.storyThreshold)
        case .quest:
            guard let quest = Self.quests[source.id] else { return (.unknown, Int.max) }
            let story = quest.availability?.minimumStory ?? Int.max
            if save?.sideQuestProgress?.missed.contains(quest.number) == true { return (.missed, story) }
            if save?.sideQuestProgress?.current.contains(quest.number) == true { return (.available, story) }
            if save?.sideQuestProgress?.locked.contains(quest.number) == true ||
                save?.sideQuestProgress?.mapLocked.contains(quest.number) == true ||
                (quest.availability?.minimumStory ?? 0) > (save?.progress.story ?? 0) {
                return (.locked, story)
            }
            return (save?.sideQuestProgress == nil ? .unknown : .available, story)
        case .chest:
            guard let save, let map = source.map else { return (.unknown, Int.max) }
            let code = String(map.drop(while: { $0 != ":" }).dropFirst())
            return (save.progress.maps.isLocked(code) ? .locked : .available, Int.max)
        }
    }

    func plan(for goals: [Formation]) -> RoutePlan {
        var nodes: [String: Step] = [:]
        var assigned: [UInt32: String] = [:]

        @discardableResult
        func add(_ source: Source) -> String {
            let (status, story) = check(source)
            guard nodes[source.id] == nil else { return source.id }
            nodes[source.id] = Step(source: source, availability: status, story: story)
            var required = Set<String>()
            if source.kind == .guild, let task = guild.tasks[source.id] {
                for dependency in task.dependencies {
                    if progress?.claimed.contains(dependency.taskID) == true ||
                        dependency.itemID.map({ GuildBookGuide.holds($0, inventory: save?.progress.inventory) }) == true { continue }
                    if let prior = guild.tasks[dependency.taskID] {
                        required.insert(add(Source(kind: .guild, id: prior.id, title: prior.name)))
                    }
                }
            }
            if source.kind == .quest, let quest = Self.quests[source.id] {
                for id in quest.dependencyIds {
                    guard let prior = Self.quests[id],
                          save?.sideQuestProgress?.completed.contains(prior.number) != true else { continue }
                    required.insert(add(Source(kind: .quest, id: id, title: prior.title)))
                }
            }
            if source.kind == .chest, let map = source.map,
               let condition = Self.openingCondition(for: map), condition.hasPrefix("支线「"),
               let end = condition.firstIndex(of: "」") {
                let name = String(condition[condition.index(condition.startIndex, offsetBy: 3)..<end])
                if let quest = Self.questsByTitle[name],
                   save?.sideQuestProgress?.completed.contains(quest.number) != true {
                    required.insert(add(Source(kind: .quest, id: quest.id, title: quest.title)))
                }
            }
            nodes[source.id]?.prerequisites.formUnion(required)
            return source.id
        }

        func consider(_ goal: Formation) {
            guard !owns(goal), assigned[goal.id] == nil,
                  let source = goal.sources.min(by: {
                      let a = check($0), b = check($1)
                      return (a.0.rawValue, a.1, $0.id) < (b.0.rawValue, b.1, $1.id)
                  }) else { return }
            let id = add(source)
            assigned[goal.id] = id
            nodes[id]?.formations.insert(goal.id)
            if let parent = goal.parent, let prior = Self.byID[parent] {
                consider(prior)
                if let before = assigned[parent], before != id {
                    nodes[id]?.prerequisites.insert(before)
                }
            }
        }

        for goal in goals { consider(goal) }
        func ordered(_ a: Step, _ b: Step) -> Bool {
            let left = (a.availability.rawValue, a.story)
            let right = (b.availability.rawValue, b.story)
            return left == right ? a.id.localizedStandardCompare(b.id) == .orderedAscending : left < right
        }
        var sequence: [Step] = []
        var remaining = nodes
        var visited = Set<String>()
        while let next = remaining.values.filter({ $0.prerequisites.isSubset(of: visited) }).min(by: ordered) {
            sequence.append(next)
            visited.insert(next.id)
            remaining.removeValue(forKey: next.id)
        }
        return RoutePlan(steps: sequence, unresolved: remaining.values.sorted(by: ordered))
    }
}

struct FormationAcquisitionPage<ArticleContent: View>: View {
    private enum Mode: String, CaseIterable { case individual = "按阵型查看", global = "全局路线" }
    private enum Filter: String, CaseIterable { case all = "全部", missing = "未取得", owned = "已取得" }

    let catalog: Catalog
    let save: TeammateSave?
    let close: () -> Void
    let refresh: () -> Void
    let openQuest: (String) -> Void
    @ViewBuilder let article: (Route, @escaping (Route) -> Void) -> ArticleContent
    @Environment(ShoppingStore.self) private var store
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("formationAcquisition.mode") private var mode = Mode.individual
    @State private var filter = Filter.all
    @State private var query = ""
    @State private var selectedFormation: UInt32?
    @State private var selectedStep: String?
    @State private var compactDetail = false
    @State private var path: [Route] = []

    private var guide: FormationAcquisition { .init(save: save) }
    private var progress: GuildTaskSave.Progress? { save?.guildTasks }
    private var detailTextSize: DynamicTypeSize {
        DynamicTypeSize.allCases.first { $0 > textSize } ?? textSize
    }

    var body: some View {
        let term = Library.normalizedSearch(query)
        let all = FormationAcquisition.formations
        let shown = all.filter { formation in
            let owned = guide.owns(formation)
            let filterMatches = filter == .all || owned == (filter == .owned)
            return filterMatches && (term.isEmpty || Library.normalizedSearch(formation.name).contains(term)
                || formation.sources.contains { Library.normalizedSearch($0.title).contains(term) })
        }
        let formation = shown.first { $0.id == selectedFormation } ?? shown.first
        let route = mode == .global ? guide.plan(for: all) : guide.plan(for: formation.map { guide.chain(for: $0) + [$0] } ?? [])
        let step = route.steps.first { $0.id == selectedStep } ?? route.steps.first
        NavigationStack(path: $path) {
            GuildGuidePanes(compactDetail: $compactDetail) {
                directory(formations: shown, selected: formation?.id, steps: route.steps, selectedStep: step?.id)
            } detail: {
                details(formation: formation, route: route, selected: step)
                    .dynamicTypeSize(detailTextSize)
                    .wikiOuterDetailNavigation(mode == .individual ? formation?.id : nil, in: shown.map(\.id)) { id in
                        selectedFormation = id
                        WikiHaptics.selection()
                    }
                    .wikiOuterDetailNavigation(mode == .global ? step?.id : nil, in: route.steps.map(\.id)) { id in
                        selectedStep = id
                        WikiHaptics.selection()
                    }
            }
            .onChange(of: mode) { _, _ in compactDetail = false }
            .navigationTitle("全阵型获取")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("返回", systemImage: "chevron.backward", action: close) }
                ToolbarItem(placement: .primaryAction) { Button("刷新存档", systemImage: "arrow.clockwise", action: refresh) }
                ShoppingShortcut()
            }
            .navigationDestination(for: Route.self) { route in
                article(route) { path.append($0) }.dynamicTypeSize(detailTextSize)
            }
        }
    }

    private func directory(formations: [FormationAcquisition.Formation], selected: UInt32?,
                           steps: [FormationAcquisition.Step], selectedStep: String?) -> some View {
        VStack(spacing: 8) {
            Picker("查看方式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, WikiPaneStyle.sidebarInset)
            if mode == .individual {
                Picker("获取状态", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, WikiPaneStyle.sidebarInset)
                TextField("搜索阵型或来源", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal, WikiPaneStyle.sidebarInset)
            }
            ScrollView {
                LazyVStack(spacing: WikiPaneStyle.sidebarSpacing) {
                    if mode == .individual {
                        ForEach(formations) { item in
                            Button {
                                selectedFormation = item.id
                                compactDetail = true
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name).font(CodexType.body.weight(.semibold))
                                        Text(item.sources.map { $0.kind.title }.joined(separator: "、"))
                                            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                    }
                                    Spacer(minLength: 0)
                                    if guide.owns(item) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.teal) }
                                }
                                .wikiSidebarRow(selected: selected == item.id)
                            }
                            .buttonStyle(.plain)
                        }
                    } else if steps.isEmpty {
                        Button { compactDetail = true } label: {
                            Label("查看收集进度", systemImage: "list.bullet").wikiSidebarRow()
                        }
                        .buttonStyle(.plain)
                    } else {
                        ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                            Button {
                                self.selectedStep = step.id
                                compactDetail = true
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(index + 1). \(step.source.title)").font(CodexType.body.weight(.semibold))
                                    Text(formationNames(step) ?? "前置步骤")
                                        .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                }
                                .wikiSidebarRow(selected: selectedStep == step.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(WikiPaneStyle.sidebarInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.sidebar)
    }

    private func details(formation: FormationAcquisition.Formation?, route: FormationAcquisition.RoutePlan,
                         selected: FormationAcquisition.Step?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                if mode == .global {
                    VStack(alignment: .leading, spacing: 6) {
                        let total = FormationAcquisition.formations
                        if save?.progress.inventory != nil {
                            Text("已取得 \(total.count(where: guide.owns)) / \(total.count) 套阵型")
                                .font(CodexType.title)
                        } else {
                            Text("全阵型获取路线").font(CodexType.title)
                            Text("读取存档后自动跳过已取得的阵型。").font(CodexType.small)
                        }
                        if let next = route.steps.first {
                            Text("下一步 · \(next.source.title)").font(CodexType.body)
                        } else if route.unresolved.isEmpty, !total.isEmpty {
                            Label("阵型卷轴已收齐", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.teal)
                        }
                    }
                    .wikiDetailCard()
                    if let selected { stepCard(selected, in: route.steps) }
                } else if let formation {
                    overview(formation)
                    ForEach(route.steps) { stepCard($0, in: route.steps) }
                } else {
                    ContentUnavailableView("没有匹配的阵型", systemImage: "square.grid.3x3")
                }
                if !route.unresolved.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("先后顺序待确认").font(CodexType.title)
                        ForEach(route.unresolved) { step in
                            sourceLink(step.source)
                        }
                    }
                    .wikiDetailCard()
                }
            }
            .padding(WikiPaneStyle.detailInset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .id(mode == .individual ? formation.map { String($0.id) } : selected?.id)
    }

    private func overview(_ formation: FormationAcquisition.Formation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(formation.name).font(CodexType.title)
            if guide.owns(formation) {
                CodexBadge(title: "卷轴已取得", tone: .teal, symbol: "checkmark")
            }
            let parents = guide.chain(for: formation)
            if !parents.isEmpty {
                Text("解锁顺序").font(CodexType.body.weight(.semibold))
                Text((parents.map(\.name) + [formation.name]).joined(separator: " → ")).font(CodexType.body)
            }
            if !formation.tiers.isEmpty {
                Text("编成升阶").font(CodexType.body.weight(.semibold))
                ForEach(Array(formation.tiers.enumerated()), id: \.offset) { _, tier in
                    if let article = tier.article, catalog.entry(for: article) != nil {
                        actionLink(tier.name) { path.append(Route(id: article)) }
                    } else {
                        Text(tier.name).font(CodexType.small)
                    }
                }
            }
            if guide.owns(formation) || formation.sources.count > 1 {
                Text("获取来源").font(CodexType.body.weight(.semibold))
                ForEach(formation.sources) { sourceLink($0) }
            }
        }
        .wikiDetailCard()
    }

    private func formationNames(_ step: FormationAcquisition.Step) -> String? {
        let names = step.formations.sorted().compactMap { FormationAcquisition.byID[$0]?.name }
        return names.isEmpty ? nil : names.joined(separator: "、")
    }

    private func stepCard(_ step: FormationAcquisition.Step, in steps: [FormationAcquisition.Step]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let number = (steps.firstIndex { $0.id == step.id } ?? 0) + 1
            Text("\(number). \(step.source.kind.title)").font(CodexType.title)
            sourceLink(step.source)
            if let names = formationNames(step) { Text("取得 \(names)").font(CodexType.body) }
            let earlier = steps.filter { step.prerequisites.contains($0.id) }
            if !earlier.isEmpty {
                Text("先完成 " + earlier.map(\.source.title).joined(separator: "、"))
                    .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
            let status = step.availability
            if status != .available || earlier.isEmpty {
                CodexBadge(title: status.title, tone: status == .available ? .blue : .gold,
                           symbol: status == .reward ? "checkmark" : (status == .locked ? "lock.fill" : nil))
            }
            switch step.source.kind {
            case .initial:
                Text("推进开篇主线并开放小队编成，即可使用初始阵型。").font(CodexType.body)
            case .chest:
                if let map = step.source.map, let condition = FormationAcquisition.openingCondition(for: map) {
                    Text("地图开放 · " + condition).font(CodexType.small)
                }
            case .quest:
                if let quest = FormationAcquisition.quests[step.id] {
                    let location = [quest.acceptance.city, quest.acceptance.place, quest.acceptance.npc].compactMap { $0 }
                    if !location.isEmpty { Text(location.joined(separator: " · ")).font(CodexType.small) }
                    ForEach(Array(quest.conditions.enumerated()), id: \.offset) { _, condition in
                        Text(condition).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    }
                }
            case .guild:
                if let task = GuildBookGuide.bundled.tasks[step.id] {
                    if let story = task.story { Text("主线 · " + story.name).font(CodexType.small) }
                    if !task.requirements.isEmpty {
                        Text("需持有 " + task.requirements.map(\.name).joined(separator: "、")).font(CodexType.small)
                    }
                    if let objective = progress?.objectives[step.id] {
                        Text("\(objective.current)/\(objective.required)").font(CodexType.number)
                    }
                    catalog.guildObjectiveText(task.objective, taskID: task.id).font(CodexType.body)
                    GuildRecruitOptions(taskID: task.id, progress: progress, save: save?.progress, catalog: catalog) {
                        path.append($0)
                    }
                    cart(for: task.id)
                }
            }
        }
        .wikiDetailCard()
    }

    @ViewBuilder private func sourceLink(_ source: FormationAcquisition.Source) -> some View {
        switch source.kind {
        case .initial: Text(source.title).font(CodexType.body)
        case .guild: actionLink(source.title) { path.append(Route(id: source.id)) }
        case .quest: actionLink(source.title) { openQuest(source.id) }
        case .chest:
            if let map = source.map {
                actionLink(source.title) { path.append(Route(id: map, point: source.marker ?? "")) }
            } else {
                Text(source.title).font(CodexType.body)
            }
        }
    }

    private func actionLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).font(CodexType.body.weight(.semibold))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(CodexType.label)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.blue)
    }

    @ViewBuilder private func cart(for id: String) -> some View {
        let materials = catalog.guildCollection(in: [id], progress: progress)
        let hunts = catalog.guildHunts(in: [id], progress: progress)
        if !materials.isEmpty || !hunts.isEmpty {
            GuildCartAddMenu(materials: materials, hunts: hunts) { items in
                store.add(items, asMinimum: true)
                WikiHaptics.selection()
            } label: {
                Label("将这一步加入购物车", systemImage: "cart.badge.plus")
                    .font(CodexType.small.weight(.semibold)).frame(minHeight: 44)
            }
        }
    }
}
