import SwiftUI

struct GuildBookGuide {
    struct Reference: Identifiable, Hashable {
        let id, name: String
    }

    struct Volume: Identifiable, Hashable {
        let item: Reference
        let taskID: String
        var id: String { item.id }
        var isEncyclopedia: Bool { item.name.hasSuffix("百科") }
    }

    struct Task: Identifiable {
        struct Dependency {
            let taskID: String
            let itemID: String?
        }

        let id, name, objective, guild: String
        let story: Reference?
        let requirements, rewards: [Reference]
        let dependencies: [Dependency]

        var storyThreshold: Int {
            story.flatMap { Int($0.id.split(separator: "-").last ?? "") } ?? 0
        }

        var rank: Int? {
            rewards.compactMap { Int($0.name.split(separator: " ").last ?? "") }.min()
        }
    }

    let volumes: [Volume]
    let tasks: [String: Task]
    private let rewardsByItem: [String: [Provider]]
    private let stockRewardsByTask: [String: [String: Int]]
    private let references: [String: Reference]
    static let bundled = Self(database: book)

    private struct Provider {
        let taskID: String
        let quantity: Int
    }

    init(database: Library) {
        let rows = database.query("""
            select q.id,q.name,
                coalesce((select f.value->>1 from json_each(q.fields) f where f.value->>0='完成要求'),''),
                coalesce((select f.value->>1 from json_each(q.fields) f where f.value->>0='所属公会'),''),
                g.label,e.id,e.name,
                exists(select 1 from json_each(e.fields) f where f.value->>0='公会凭证'),coalesce(d.amount,'1')
            from edge g join entry q on q.id=g.a and q.kind='公会任务' join entry e on e.id=g.b
            left join relation_detail d using(a,b,label)
            where g.label in ('前置凭证任务','需要持有','主线开放条件','领取奖励')
            order by q.id,g.label,e.id
            """)
        let grouped = Dictionary(grouping: rows, by: { $0[0] })
        let rewards = rows.filter { $0[4] == "领取奖励" }
        let providers = Dictionary(grouping: rewards, by: { $0[5] }).mapValues { Set($0.map { $0[0] }) }
        rewardsByItem = Dictionary(grouping: rewards, by: { $0[5] }).mapValues {
            $0.map { Provider(taskID: $0[0], quantity: max(1, Int($0[8]) ?? 1)) }
        }
        stockRewardsByTask = Dictionary(grouping: rewards, by: { $0[0] }).mapValues { rows in
            Dictionary(rows.map { ($0[5], max(1, Int($0[8]) ?? 1)) }, uniquingKeysWith: max)
        }
        references = Dictionary(rows.map { ($0[5], Reference(id: $0[5], name: $0[6])) }, uniquingKeysWith: { first, _ in first })
        volumes = rewards.compactMap { row -> Volume? in
            guard row[6].hasSuffix("辞典") || row[6].hasSuffix("词典") || row[6].hasSuffix("百科") else { return nil }
            return Volume(item: .init(id: row[5], name: row[6]), taskID: row[0])
        }.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }

        tasks = grouped.compactMapValues { rows in
            guard let first = rows.first else { return nil }
            func links(_ kind: String) -> [Reference] {
                rows.filter { $0[4] == kind }.map { Reference(id: $0[5], name: $0[6]) }
            }
            let requirements = links("需要持有")
            let prerequisites = links("前置凭证任务")
            var dependencies = requirements.compactMap { requirement -> Task.Dependency? in
                let choices = providers[requirement.id, default: []].subtracting([first[0]])
                let linked = prerequisites.first { choices.contains($0.id) }?.id
                guard let task = linked ?? (choices.count == 1 ? choices.first : nil) else { return nil }
                return .init(taskID: task, itemID: requirement.id)
            }
            let linked = Set(dependencies.map(\.taskID))
            dependencies += prerequisites.filter { !linked.contains($0.id) }.map { .init(taskID: $0.id, itemID: nil) }
            return Task(id: first[0], name: first[1], objective: first[2], guild: first[3],
                        story: links("主线开放条件").first, requirements: requirements,
                        rewards: rows.filter { $0[4] == "领取奖励" && $0[7] == "1" }
                            .map { .init(id: $0[5], name: $0[6]) }, dependencies: dependencies)
        }
    }

    func isAcquired(_ volume: Volume, progress: GuildTaskSave.Progress?, inventory: [UInt32: Int]?) -> Bool {
        progress?.claimed.contains(volume.taskID) == true || Self.holds(volume.item.id, inventory: inventory)
    }

    func chain(for volume: Volume, progress: GuildTaskSave.Progress?, inventory: [UInt32: Int]?,
               remainingOnly: Bool = false) -> [Task] {
        if remainingOnly && isAcquired(volume, progress: progress, inventory: inventory) { return [] }
        return chain(to: volume.taskID, progress: progress, inventory: inventory, remainingOnly: remainingOnly)
    }

    private func chain(to taskID: String, progress: GuildTaskSave.Progress?, inventory: [UInt32: Int]?,
                       remainingOnly: Bool) -> [Task] {
        var visited = Set<String>()
        var chain: [Task] = []
        func visit(_ id: String) {
            guard visited.insert(id).inserted, let task = tasks[id],
                  !remainingOnly || progress?.claimed.contains(id) != true else { return }
            for dependency in task.dependencies {
                if remainingOnly, let requirement = dependency.itemID, Self.holds(requirement, inventory: inventory) { continue }
                visit(dependency.taskID)
            }
            chain.append(task)
        }
        visit(taskID)
        return chain
    }

    static func holds(_ id: String, inventory: [UInt32: Int]?) -> Bool {
        guard let item = UInt32(id.dropFirst("item:".count)), let inventory else { return false }
        return inventory[item, default: 0] > 0
    }
}

extension GuildBookGuide {
    enum Step {
        case task(Task, reward: Reference?)
        case collect(ShoppingItem, book: Reference?, needsReview: Bool)
        case craft(Catalog.DismantleRecipe, output: ShoppingItem)
    }

    struct SupplyPlan {
        var steps: [Step] = []
        var supplies: [String: ShoppingItem] = [:]
        let initialStock: [String: Int]
        var stock: [String: Int]
        var scheduled = Set<String>()
        var incomplete = 0

        var taskIDs: [String] {
            steps.compactMap { if case .task(let task, _) = $0 { task.id } else { nil } }
        }

        func collection(for steps: ClosedRange<Int>) -> [ShoppingItem] {
            var materials: [String: ShoppingItem] = [:]
            for step in self.steps[steps] {
                guard case .collect(let item, _, _) = step else { continue }
                materials[item.id, default: .init(id: item.id, name: item.name, quantity: 0)].quantity += item.quantity
            }
            return materials.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }

        mutating func collect(_ item: ShoppingItem, book: Reference? = nil, needsReview: Bool = false) {
            steps.append(.collect(item, book: book, needsReview: needsReview))
            supplies[item.id, default: .init(id: item.id, name: item.name, quantity: 0)].quantity += item.quantity
            stock[item.id, default: 0] += item.quantity
            if needsReview { incomplete += 1 }
        }
    }

    func supplyPlan(for volume: Volume, catalog: Catalog, save: TeammateSave?) -> SupplyPlan {
        let targets = isAcquired(volume, progress: save?.guildTasks, inventory: save?.progress.inventory)
            ? [] : [volume.taskID]
        return supplyPlan(targets: targets, catalog: catalog, save: save)
    }

    func globalPlan(catalog: Catalog, save: TeammateSave?) -> SupplyPlan {
        let progress = save?.guildTasks
        let inventory = save?.progress.inventory
        let pending = volumes.filter { !isAcquired($0, progress: progress, inventory: inventory) }
        let required = Set(pending.flatMap {
            chain(for: $0, progress: progress, inventory: inventory, remainingOnly: true).map(\.id)
        })
        // Among independent tasks, prefer attainable ranks, then ready rewards and game task order.
        func priority(_ task: Task) -> (Int, Int, Int, String, Int, String) {
            let story = max(0, task.storyThreshold - (save?.progress.story ?? 0))
            let ready = progress?.objectives[task.id]?.remaining == 0 ? 0 : 1
            let number = Int(task.id.split(separator: ":").last ?? "") ?? 0
            return (story, task.rank ?? Int.max, ready, task.guild, number, task.id)
        }
        let ordered = required.compactMap { tasks[$0] }.sorted { priority($0) < priority($1) }.map(\.id)
        return supplyPlan(targets: ordered, catalog: catalog, save: save)
    }

    private func supplyPlan(targets: [String], catalog: Catalog, save: TeammateSave?) -> SupplyPlan {
        let progress = save?.guildTasks
        let inventory = save?.progress.inventory
        let stock = Dictionary(uniqueKeysWithValues: (save?.progress.craftingInventory ?? [:]).map { ("item:\($0.key)", $0.value) })
        var result = SupplyPlan(initialStock: stock, stock: stock)
        guard !targets.isEmpty else { return result }
        let rules = MaterialProgressRules.bundled
        var directCache: [String: (available: Bool, books: Set<UInt32>)] = [:]
        var recipeVisits = 0

        func schedule(_ id: String, reward: Reference?, in plan: SupplyPlan, trail: Set<String>) -> SupplyPlan? {
            guard !trail.contains(id), let task = tasks[id] else { return nil }
            if plan.scheduled.contains(id) || progress?.claimed.contains(id) == true { return plan }
            var next = plan
            let trail = trail.union([id])
            for dependency in task.dependencies {
                if let item = dependency.itemID, next.stock[item, default: 0] > 0 { continue }
                let required = dependency.itemID.flatMap { references[$0] }
                guard let followed = schedule(dependency.taskID, reward: required, in: next, trail: trail) else { return nil }
                next = followed
                if let required, next.stock[required.id, default: 0] == 0, progress?.locked.contains(id) != false {
                    next.collect(.init(id: required.id, name: required.name, quantity: 1), needsReview: true)
                }
            }
            let objective = progress?.objectives[id]
            if objective?.remaining != 0 {
                for var item in catalog.guildCollection(in: [id], progress: nil) {
                    let partyStock = max(0, (objective?.current ?? 0) - next.initialStock[item.id, default: 0])
                    item.quantity = max(0, item.quantity - partyStock)
                    guard let supplied = require(item, consume: false, in: next, trail: trail) else { return nil }
                    next = supplied
                }
            }
            next.scheduled.insert(id)
            next.steps.append(.task(task, reward: reward))
            for (item, quantity) in stockRewardsByTask[id, default: [:]] { next.stock[item, default: 0] += quantity }
            return next
        }

        func require(_ item: ShoppingItem, consume: Bool, in plan: SupplyPlan, trail: Set<String>) -> SupplyPlan? {
            var missing = item
            missing.quantity = max(0, item.quantity - plan.stock[item.id, default: 0])
            var supplied = plan
            if missing.quantity > 0 {
                guard !trail.contains(item.id) else { return nil }
                let trail = trail.union([item.id])
                let direct = directCache[item.id] ?? rules.directAcquisition(of: item.id, progress: save?.progress)
                directCache[item.id] = direct
                if direct.available {
                    supplied.collect(missing)
                } else {
                    var candidates: [SupplyPlan] = []
                    for provider in rewardsByItem[item.id, default: []] where provider.quantity >= missing.quantity
                        && !plan.scheduled.contains(provider.taskID) && progress?.claimed.contains(provider.taskID) != true {
                        guard let candidate = schedule(provider.taskID, reward: references[item.id] ?? .init(id: item.id, name: item.name),
                                                       in: plan, trail: trail), candidate.stock[item.id, default: 0] >= item.quantity else { continue }
                        candidates.append(candidate)
                    }
                    for id in direct.books.sorted() {
                        let key = "item:\(id)"
                        guard let reference = references[key], plan.stock[key, default: 0] > 0 ||
                                rewardsByItem[key]?.contains(where: { !trail.contains($0.taskID) && progress?.claimed.contains($0.taskID) != true }) == true,
                              var candidate = require(.init(id: key, name: reference.name, quantity: 1), consume: false,
                                                      in: plan, trail: trail) else { continue }
                        candidate.collect(missing, book: reference)
                        candidates.append(candidate)
                    }
                    let recipes = catalog.craftingRecipes(for: item.id)
                    for recipe in recipes where recipeVisits < 240 {
                        recipeVisits += 1
                        let count = (missing.quantity + recipe.yield - 1) / recipe.yield
                        var candidate: SupplyPlan? = plan
                        let inputs = recipe.materials + [recipe.base].compactMap { $0 }
                        let blueprints = Set(WeaponBlueprint.byBranch[recipe.id, default: []].map(\.id))
                        for requirement in recipe.requirements {
                            guard let previous = candidate else { break }
                            candidate = require(.init(id: requirement.id, name: requirement.name, quantity: 1),
                                                consume: false, in: previous, trail: trail)
                        }
                        for input in inputs {
                            guard let previous = candidate else { break }
                            let consumed = !blueprints.contains(input.id)
                            let quantity = consumed ? max(1, input.quantity) * count : 1
                            candidate = require(.init(id: input.id, name: input.name, quantity: quantity),
                                                consume: consumed, in: previous, trail: trail)
                            if input.unknownQuantity { candidate?.incomplete += 1 }
                        }
                        if var candidate {
                            var output = missing
                            output.quantity = count * recipe.yield
                            candidate.steps.append(.craft(recipe, output: output))
                            candidate.stock[item.id, default: 0] += output.quantity
                            candidates.append(candidate)
                        }
                    }
                    if let best = candidates.min(by: { ($0.incomplete, $0.steps.count) < ($1.incomplete, $1.steps.count) }) {
                        supplied = best
                    } else if !recipes.isEmpty && inputsCouldCycle(recipes, trail: trail) {
                        return nil
                    } else {
                        supplied.collect(missing, needsReview: true)
                    }
                }
            }
            if consume { supplied.stock[item.id, default: 0] -= item.quantity }
            return supplied
        }

        func inputsCouldCycle(_ recipes: [Catalog.DismantleRecipe], trail: Set<String>) -> Bool {
            recipes.allSatisfy { recipe in
                (recipe.materials + recipe.requirements + [recipe.base].compactMap { $0 }).contains { trail.contains($0.id) }
            }
        }

        var pending = targets
        while !pending.isEmpty && !_Concurrency.Task.isCancelled {
            pending.removeAll { result.scheduled.contains($0) }
            guard !pending.isEmpty else { break }
            let pendingIDs = Set(pending)
            let index = pending.firstIndex { id in
                tasks[id]?.dependencies.allSatisfy { dependency in
                    !pendingIDs.contains(dependency.taskID) ||
                        dependency.itemID.map { result.stock[$0, default: 0] > 0 } == true
                } == true
            } ?? pending.startIndex
            let id = pending.remove(at: index)
            let reward = volumes.first { $0.taskID == id }?.item
            recipeVisits = 0
            if let next = schedule(id, reward: reward, in: result, trail: []) {
                result = next
                continue
            }
            // Keep unresolved branches visible while preserving earlier tasks and stock.
            for task in chain(to: id, progress: progress, inventory: inventory, remainingOnly: true)
                where result.scheduled.insert(task.id).inserted {
                for var item in catalog.guildCollection(in: [task.id], progress: nil) {
                    guard progress?.objectives[task.id]?.remaining != 0 else { continue }
                    let equipped = max(0, (progress?.objectives[task.id]?.current ?? 0) - stock[item.id, default: 0])
                    item.quantity -= result.stock[item.id, default: 0] + equipped
                    if item.quantity > 0 { result.collect(item, needsReview: true) }
                }
                result.steps.append(.task(task, reward: volumes.first { $0.taskID == task.id }?.item))
                for (item, count) in stockRewardsByTask[task.id, default: [:]] { result.stock[item, default: 0] += count }
            }
            result.incomplete += 1
        }
        return result
    }
}

struct GuildBookGuidePage<ArticleContent: View>: View {
    private enum GuideMode: String, CaseIterable { case individual = "按书查看", global = "全局路线" }
    private enum BookFilter: String, CaseIterable { case all = "全部", dictionaries = "辞典", encyclopedias = "百科" }

    let catalog: Catalog
    let save: TeammateSave?
    let close: () -> Void
    let refresh: () -> Void
    @ViewBuilder let article: (Route, @escaping (Route) -> Void) -> ArticleContent
    @Environment(ShoppingStore.self) private var store
    @State private var path = NavigationPath()
    @Environment(\.dynamicTypeSize) private var textSize
    private struct BookRequest: Equatable {
        let volume: String
        let snapshot: UUID?
    }

    @State private var loadedBook: (request: BookRequest, plan: GuildBookGuide.SupplyPlan)?
    @State private var chosenBook: String?
    @State private var chosenGoal: String?
    @State private var compactDetail = false
    @State private var query = ""
    @AppStorage("guildBookGuide.mode") private var mode = GuideMode.individual
    @State private var globalPlan: GuildBookGuide.SupplyPlan?
    @State private var plannedSnapshot: UUID?
    @State private var filter = BookFilter.all
    @State private var lastAdded: [String: Int] = [:]

    private var guide: GuildBookGuide { .bundled }
    private var progress: GuildTaskSave.Progress? { save?.guildTasks }
    private var inventory: [UInt32: Int]? { save?.progress.inventory }

    var body: some View {
        NavigationStack(path: $path) {
            workspace
                .onChange(of: mode) { _, _ in compactDetail = false }
                .task(id: mode == .global ? .global(save?.progress.snapshotID) : LoadKey.idle) {
                    if mode == .global { await loadGlobalPlan() }
                }
                .navigationTitle("公会辞典与百科")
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

    private enum LoadKey: Equatable { case idle, global(UUID?) }

    private var detailTextSize: DynamicTypeSize {
        DynamicTypeSize.allCases.first { $0 > textSize } ?? textSize
    }

    private var workspace: some View {
        GuildGuidePanes(compactDetail: $compactDetail) {
            sidebar
        } detail: {
            detail
        }
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            Picker("解锁方式", selection: $mode) {
                ForEach(GuideMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, WikiPaneStyle.sidebarInset)
            if mode == .individual { directory } else { goalDirectory }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.sidebar)
    }

    private var detail: some View {
        Group {
            if mode == .global {
                let groups = plannedSnapshot == save?.progress.snapshotID ? goalGroups : []
                let current = groups.first { $0.id == chosenGoal } ?? groups.first
                globalRoute.wikiOuterDetailNavigation(current?.id, in: groups.map(\.id)) { id in
                    chosenGoal = id
                    WikiHaptics.selection()
                }
            } else if let selectedBook {
                let ordered = filteredBooks.filter { !$0.isEncyclopedia } + filteredBooks.filter(\.isEncyclopedia)
                bookDetail(selectedBook).id(selectedBook.id)
                    .wikiOuterDetailNavigation(selectedBook.id, in: ordered.map(\.id)) { id in
                        chosenBook = id
                        WikiHaptics.selection()
                    }
            } else {
                ContentUnavailableView("没有匹配的书籍", systemImage: "book.closed")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dynamicTypeSize(detailTextSize)
        .background(Palette.paper)
    }

    private var selectedBook: GuildBookGuide.Volume? {
        let books = filteredBooks
        return books.first { $0.id == chosenBook } ?? books.first { !$0.isEncyclopedia } ?? books.first
    }

    private var filteredBooks: [GuildBookGuide.Volume] {
        let term = Library.normalizedSearch(query)
        return guide.volumes.filter { volume in
            let matchesType = filter == .all || volume.isEncyclopedia == (filter == .encyclopedias)
            let guild = guide.tasks[volume.taskID]?.guild ?? ""
            return matchesType && (term.isEmpty || Library.normalizedSearch(volume.item.name + guild).contains(term))
        }
    }

    private var directory: some View {
        let volumes = filteredBooks
        let activeID = selectedBook?.id
        return VStack(spacing: 8) {
            Picker("书籍类型", selection: $filter) {
                ForEach(BookFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, WikiPaneStyle.sidebarInset)
            if volumes.isEmpty {
                ContentUnavailableView("没有匹配的书籍", systemImage: "book.closed")
            } else {
                List {
                    volumeSection("辞典", volumes: volumes.filter { !$0.isEncyclopedia }, selectedID: activeID)
                    volumeSection("百科", volumes: volumes.filter(\.isEncyclopedia), selectedID: activeID)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Palette.sidebar)
        .searchable(text: $query, prompt: "搜索书名或公会")
    }

    @ViewBuilder private func volumeSection(_ title: String, volumes: [GuildBookGuide.Volume], selectedID: String?) -> some View {
        if !volumes.isEmpty {
            Section(title) {
                ForEach(volumes) { volume in
                    Button {
                        chosenBook = volume.id
                        compactDetail = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: volume.isEncyclopedia ? "books.vertical" : "book.closed")
                                .foregroundStyle(Palette.gold)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                ReferenceItemTitle(title: volume.item.name, id: volume.id)
                                    .font(CodexType.body.weight(.semibold))
                                if let task = guide.tasks[volume.taskID] {
                                    Text(task.name).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                }
                            }
                            Spacer(minLength: 4)
                            if guide.isAcquired(volume, progress: progress, inventory: inventory) {
                                CodexBadge(title: "已取得", tone: .teal, symbol: "checkmark", iconOnly: true)
                            } else {
                                rewardCheck(for: volume.taskID, iconOnly: true)
                            }
                        }
                        .wikiSidebarRow(selected: selectedID == volume.id)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 3, leading: WikiPaneStyle.sidebarInset,
                                             bottom: 3, trailing: WikiPaneStyle.sidebarInset))
                }
            }
            .listSectionSeparator(.hidden)
        }
    }

    private func bookDetail(_ volume: GuildBookGuide.Volume) -> some View {
        let request = BookRequest(volume: volume.id, snapshot: save?.progress.snapshotID)
        return Group {
            if let loadedBook, loadedBook.request == request {
                plan(volume, supply: loadedBook.plan)
            } else {
                ProgressView("正在整理解锁步骤")
            }
        }
        .task(id: request) {
            guard loadedBook?.request != request else { return }
            let worker = Task.detached(priority: .userInitiated) { [catalog, save] in
                GuildBookGuide.bundled.supplyPlan(for: volume, catalog: catalog, save: save)
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            loadedBook = (request, result)
        }
    }

    private func plan(_ volume: GuildBookGuide.Volume, supply plan: GuildBookGuide.SupplyPlan) -> some View {
        let chain = guide.chain(for: volume, progress: progress, inventory: inventory)
        let remaining = Set(plan.taskIDs)
        let finished = chain.filter { !remaining.contains($0.id) }.map { task in
            GuildBookGuide.Step.task(task, reward: task.id == volume.taskID ? volume.item : nil)
        }
        let steps = finished + plan.steps
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                VStack(alignment: .leading, spacing: 8) {
                    Palette.referenceTitle(volume.item.name, id: volume.id).font(CodexType.title).accessibilityAddTraits(.isHeader)
                    if let next = plan.steps.first {
                        Text("下一步").font(CodexType.title)
                        nextAction(for: next).font(CodexType.body)
                    } else if guide.isAcquired(volume, progress: progress, inventory: inventory) {
                        Label("已取得", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.teal)
                    }
                    if plan.incomplete > 0 {
                        Text("部分取得条件需要确认，见下方步骤。")
                            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                    }
                    cartMenu("将剩余目标加入购物车", taskIDs: plan.taskIDs, volume: volume.id,
                             collection: plan.supplies.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
                    if let count = lastAdded[volume.id] {
                        Text("已加入 \(count) 项").font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                    }
                }
                .wikiDetailCard()
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    stepCard(step, number: index + 1, next: index == finished.count,
                             remaining: remaining, scope: volume.id)
                }
            }
            .padding(WikiPaneStyle.detailInset)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.paper)

    }

    private struct GoalGroup: Identifiable {
        let task: GuildBookGuide.Task
        let steps: ClosedRange<Int>
        var id: String { task.id }
    }

    private var goalGroups: [GoalGroup] {
        guard let plan = globalPlan, plannedSnapshot == save?.progress.snapshotID else { return [] }
        var start = 0
        return plan.steps.enumerated().compactMap { index, step in
            guard case .task(let task, _) = step else { return nil }
            defer { start = index + 1 }
            return GoalGroup(task: task, steps: start...index)
        }
    }

    private func goalReward(_ task: GuildBookGuide.Task) -> GuildBookGuide.Reference? {
        task.rewards.first ?? guide.volumes.first { $0.taskID == task.id }?.item
    }

    private func goalTitle(_ task: GuildBookGuide.Task) -> Text {
        guard let goal = goalReward(task) else { return Text(task.name) }
        return Palette.referenceTitle(goal.name, id: goal.id)
    }

    @ViewBuilder private var goalDirectory: some View {
        if globalPlan == nil || plannedSnapshot != save?.progress.snapshotID {
            ProgressView("正在整理全局路线").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let groups = goalGroups
            let active = groups.first { $0.id == chosenGoal } ?? groups.first
            if groups.isEmpty {
                Button {
                    compactDetail = true
                } label: {
                    Label("路线已完成", systemImage: "checkmark.circle").foregroundStyle(Palette.teal)
                        .wikiSidebarRow()
                }
                .buttonStyle(.plain)
                .padding(.horizontal, WikiPaneStyle.sidebarInset)
            } else {
                ScrollView {
                    LazyVStack(spacing: WikiPaneStyle.sidebarSpacing) {
                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            Button {
                                chosenGoal = group.id
                                compactDetail = true
                            } label: {
                                HStack(spacing: 8) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("\(index + 1). \(goalTitle(group.task))").font(CodexType.body.weight(.semibold))
                                        if goalReward(group.task) != nil {
                                            Text(group.task.name).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                    rewardCheck(for: group.id, iconOnly: true)
                                }
                                .wikiSidebarRow(selected: active?.id == group.id)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(WikiPaneStyle.sidebarInset)
                }
            }
        }
    }

    @ViewBuilder private var globalRoute: some View {
        Group {
            if let globalPlan, plannedSnapshot == save?.progress.snapshotID {
                let owned = guide.volumes.filter { guide.isAcquired($0, progress: progress, inventory: inventory) }.count
                let remaining = Set(globalPlan.taskIDs)
                let groups = goalGroups
                let selected = groups.first { $0.id == chosenGoal } ?? groups.first
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("已取得 \(owned) / \(guide.volumes.count) 本", systemImage: "books.vertical")
                                .font(CodexType.title)
                            if let next = globalPlan.steps.first {
                                if let current = groups.first, current.id == selected?.id {
                                    Text("当前目标 · \(goalTitle(current.task))").font(CodexType.body.weight(.semibold))
                                    Text("下一步 · \(nextAction(for: next))").font(CodexType.body)
                                }
                                if globalPlan.incomplete > 0 {
                                    Text("部分材料的取得条件需要确认。")
                                        .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                }
                                if let selected {
                                    let feedbackKey = "global:" + selected.id
                                    cartMenu("将这一步加入购物车", taskIDs: [selected.id], volume: feedbackKey,
                                             collection: globalPlan.collection(for: selected.steps))
                                    if let count = lastAdded[feedbackKey] {
                                        Text("已加入 \(count) 项").font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                    }
                                }
                            } else if owned > 0 {
                                Label("辞典与百科已全部取得", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.teal)
                            }
                            if save == nil { Text("读取存档后可跳过已有的书和凭证。").font(CodexType.label) }
                        }
                        .wikiDetailCard()
                        if let selected {
                            goalTitle(selected.task).font(CodexType.title).accessibilityAddTraits(.isHeader)
                            ForEach(selected.steps, id: \.self) { index in
                                stepCard(globalPlan.steps[index], number: index + 1, next: index == 0,
                                         remaining: remaining, scope: "global")
                            }
                        }
                    }
                    .padding(WikiPaneStyle.detailInset)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                }
                .id(selected?.id)
            } else {
                ProgressView("正在整理全局路线").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.paper)
    }

    private func loadGlobalPlan() async {
        let snapshot = save?.progress.snapshotID
        guard globalPlan == nil || plannedSnapshot != snapshot else { return }
        let worker = Task.detached(priority: .userInitiated) { [catalog, save] in
            GuildBookGuide.bundled.globalPlan(catalog: catalog, save: save)
        }
        let plan = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        globalPlan = plan
        plannedSnapshot = snapshot
    }

    @ViewBuilder private func stepCard(_ step: GuildBookGuide.Step, number: Int, next: Bool,
                                       remaining: Set<String>, scope: String) -> some View {
        switch step {
        case .task(let task, let reward):
            taskStep(task, number: number, next: next, needed: remaining.contains(task.id),
                     reward: reward, volume: scope)
        case .collect(let item, let requiredBook, let needsReview):
            let detail = requiredBook.map { Text("需先持有 \(Palette.referenceTitle($0.name, id: $0.id))") }
                ?? (needsReview ? Text("查看获取来源或开放条件") : nil)
            supplyStep(actionTitle("取得", item: item), route: item.id, number: number, detail: detail, item: item)
        case .craft(let recipe, let output):
            supplyStep(actionTitle("制作", item: output), route: recipe.id, number: number,
                       detail: Palette.referenceTitle(recipe.name, id: recipe.id))
        }
    }

    private func rewardCheckTitle(for taskID: String) -> String? {
        guard let progress, !progress.claimed.contains(taskID),
              progress.objectives[taskID]?.remaining == 0 else { return nil }
        return progress.locked.contains(taskID) ? "任务进度已满" : "可领取奖励"
    }

    @ViewBuilder private func rewardCheck(for taskID: String, iconOnly: Bool = false) -> some View {
        if let title = rewardCheckTitle(for: taskID) {
            CodexBadge(title: title, tone: .gold, symbol: "checkmark", iconOnly: iconOnly)
        }
    }

    private func taskStep(_ task: GuildBookGuide.Task, number: Int, next: Bool, needed: Bool,
                          reward: GuildBookGuide.Reference?, volume: String) -> some View {
        let claimed = progress?.claimed.contains(task.id) == true
        let locked = progress?.locked.contains(task.id) == true
        let objective = progress?.objectives[task.id]
        let completedObjective = rewardCheckTitle(for: task.id) != nil
        return VStack(alignment: .leading, spacing: 9) {
            if volume == "global", let goal = goalReward(task) {
                stepLink(Palette.referenceTitle(goal.name, id: goal.id), route: task.id, number: number)
                Text(task.name).font(CodexType.small.weight(.semibold))
            } else {
                stepLink(Text(task.name), route: task.id, number: number)
            }
            HStack(spacing: 5) {
                if claimed { CodexBadge(title: "已领取", tone: .teal) }
                else if completedObjective {
                    rewardCheck(for: task.id)
                    if locked { CodexBadge(title: "待解锁", tone: .gold, symbol: "lock.fill", iconOnly: true) }
                } else if !needed { CodexBadge(title: "已满足后续要求", tone: .teal) }
                else if locked { CodexBadge(title: "待解锁", tone: .gold, symbol: "lock.fill") }
                else if next && progress != nil { CodexBadge(title: "当前可做", tone: .blue) }
                if let objective, !claimed, needed || completedObjective {
                    Text("\(objective.current)/\(objective.required)").font(CodexType.number)
                }
            }
            if let story = task.story {
                Text("主线 · \(story.name)").font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
            if !task.requirements.isEmpty {
                Text("需持有 \(referenceList(task.requirements))")
                    .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
            if !task.objective.isEmpty {
                catalog.guildObjectiveText(task.objective, taskID: task.id).font(CodexType.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !claimed, needed {
                GuildRecruitOptions(taskID: task.id, progress: progress, save: save?.progress, catalog: catalog) {
                    path.append($0)
                }
            }
            let rewards = task.rewards + [reward].compactMap { $0 }.filter { !task.rewards.contains($0) }
            if !rewards.isEmpty {
                Text("回\(task.guild)领取 \(referenceList(rewards))")
                    .font(CodexType.small.weight(.semibold)).foregroundStyle(Palette.gold)
            }
            if needed, volume != "global" { cartMenu("加入这一步的目标", taskIDs: [task.id], volume: volume) }
        }
        .wikiDetailCard()
    }

    private func referenceList(_ items: [GuildBookGuide.Reference]) -> Text {
        items.enumerated().reduce(Text("")) { result, pair in
            let name = Palette.referenceTitle(pair.element.name, id: pair.element.id)
            return Text("\(result)\(pair.offset == 0 ? "" : "、")\(name)")
        }
    }

    private func actionTitle(_ verb: String, item: ShoppingItem) -> Text {
        let title = item.name + MaterialStock.suffix(item: item.id, inventory: inventory)
        return Text("\(verb) \(Palette.referenceTitle(title, id: item.id)) ×\(item.quantity)")
    }

    private func supplyStep(_ title: Text, route: String, number: Int, detail: Text?, item: ShoppingItem? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            stepLink(title, route: route, number: number)
            if let detail { detail.font(CodexType.small).foregroundStyle(Palette.secondaryInk) }
            if let item { MaterialProgressBadge(shoppingItem: item.id) }
        }
        .wikiDetailCard()
    }

    private func stepLink(_ title: Text, route: String, number: Int) -> some View {
        NavigationLink(value: Route(id: route)) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(number). \(title)").font(CodexType.body.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(CodexType.label).accessibilityHidden(true)
            }
            .foregroundStyle(Palette.blue)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func nextAction(for step: GuildBookGuide.Step) -> Text {
        let task: GuildBookGuide.Task
        switch step {
        case .collect(let item, _, _): return actionTitle("取得", item: item)
        case .craft(_, let item): return actionTitle("制作", item: item)
        case .task(let target, _): task = target
        }
        if progress?.locked.contains(task.id) == true {
            if let story = task.story, let threshold = Int(story.id.split(separator: "-").last ?? ""),
               let current = save?.progress.story, current < threshold { return Text("先推进主线 · \(story.name)") }
            if let missing = task.requirements.first(where: { !GuildBookGuide.holds($0.id, inventory: inventory) }) {
                return Text("先取得 \(Palette.referenceTitle(missing.name, id: missing.id))")
            }
            return Text("查看开放条件 · \(task.name)")
        }
        if progress?.objectives[task.id]?.remaining == 0 { return Text("回\(task.guild)领取奖励") }
        return Text(task.name)
    }

    @ViewBuilder private func cartMenu(_ title: String, taskIDs: [String], volume: String,
                                       collection: [ShoppingItem]? = nil) -> some View {
        let materials = collection ?? catalog.guildCollection(in: taskIDs, progress: progress)
        let hunts = catalog.guildHunts(in: taskIDs, progress: progress)
        if !materials.isEmpty || !hunts.isEmpty {
            GuildCartAddMenu(materials: materials, hunts: hunts) { items in
                store.add(items, asMinimum: true)
                lastAdded[volume] = Set(items.map(\.id)).count
                WikiHaptics.selection()
            } label: {
                Label(title, systemImage: "cart.badge.plus")
                    .font(CodexType.small.weight(.semibold))
                    .frame(minHeight: 44, alignment: .leading)
            }
        }
    }
}

struct GuildRecruitOptions: View {
    let taskID: String
    let progress: GuildTaskSave.Progress?
    let save: MaterialSaveProgress?
    let catalog: Catalog
    let open: (Route) -> Void

    private struct Offer: Decodable, Identifiable {
        let id, name, career, city, map: String
        let character, category, price, storyMin, storyMax, brMin, brMax: Int
        let recruiter, hasEventGate: Bool
        let prerequisite: String?
        let requiredItem: UInt32?
    }

    private struct Candidate: Identifiable {
        let offer: Offer
        let blockers: [String]
        let checks: [String]
        var id: String { offer.id }
        var priority: Int { blockers.isEmpty ? (checks.isEmpty ? 0 : 1) : 2 }
    }

    private static let offersByCareer: [Int: [Offer]] = {
        guard let url = Bundle.main.url(forResource: "guild-recruits", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url),
              let offers = try? JSONDecoder().decode([Offer].self, from: data) else { return [:] }
        return Dictionary(grouping: offers, by: \.category)
    }()

    var body: some View {
        if let category = GuildTaskSave.requiredCareers[taskID], progress?.claimed.contains(taskID) != true,
           let offers = Self.offersByCareer[category] {
            if progress?.objectives[taskID]?.remaining == 0 {
                let names = Set((progress?.charactersByCareer[category] ?? []).compactMap {
                    TeammateSave.characterNames[$0]
                }).sorted()
                if !names.isEmpty {
                    Label("已有符合职业的队员 · \(names.joined(separator: "、"))", systemImage: "checkmark.circle")
                        .font(CodexType.small).foregroundStyle(Palette.teal)
                }
            } else {
                let candidates = offers.filter { offer in
                    progress?.recruitedCharacters.contains(offer.character) != true
                        && !(offer.storyMax > 0 && (save?.story ?? 0) > offer.storyMax)
                }.map(candidate).sorted {
                    ($0.priority, save == nil ? $0.offer.storyMin : 0, $0.offer.price, $0.offer.id)
                        < ($1.priority, save == nil ? $1.offer.storyMin : 0, $1.offer.price, $1.offer.id)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("对应职业的招募地点").font(CodexType.body.weight(.semibold))
                    if candidates.isEmpty {
                        Text("当前没有合适的未招募人选。可在「技能学习 → 职业」查看现有队员的转职条件。")
                            .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    }
                    ForEach(candidates.prefix(3)) { row($0) }
                    if candidates.count > 3 {
                        DisclosureGroup("其他招募人选（\(candidates.count - 3)）") {
                            ForEach(candidates.dropFirst(3)) { row($0) }
                        }
                        .font(CodexType.small)
                    }
                }
            }
        }
    }

    private func candidate(_ offer: Offer) -> Candidate {
        var blockers: [String] = []
        var checks: [String] = []
        if let save {
            if let story = save.story, story < offer.storyMin {
                let milestone = catalog.entry(for: "story:scenario-0-\(offer.storyMin)")?.name
                blockers.append(milestone.flatMap { $0 == "主线进度待考证" ? nil : "主线 · " + $0 } ?? "主线进度未到")
            }
            if save.maps.isLocked(offer.map) { blockers.append("地点未解锁") }
        } else {
            checks.append("读取存档后可核对招募进度")
        }
        if let prerequisite = offer.prerequisite, progress?.claimed.contains(prerequisite) != true {
            let title = catalog.entry(for: prerequisite)?.name ?? "前置公会任务"
            if progress == nil { checks.append("需完成并领取「\(title)」") }
            else { blockers.append("需完成并领取「\(title)」") }
        }
        if let item = offer.requiredItem, (save?.inventory?[item] ?? 0) <= 0 {
            let title = catalog.entry(for: "item:\(item)")?.name ?? "指定凭证"
            if save?.inventory == nil { checks.append("需持有" + title) }
            else { blockers.append("需持有" + title) }
        }
        if let rank = progress?.battleRank {
            if rank < offer.brMin { blockers.append("需 BR \(offer.brMin)，当前 \(rank)") }
            if offer.brMax > 0 && rank > offer.brMax { blockers.append("已超过招募 BR 上限 \(offer.brMax)") }
        } else {
            if offer.brMin > 0 { checks.append("需 BR \(offer.brMin)") }
            if offer.brMax > 0 { checks.append("BR 上限 \(offer.brMax)") }
        }
        if offer.hasEventGate { checks.append("另有事件条件，需在游戏中确认") }
        return Candidate(offer: offer, blockers: blockers, checks: checks)
    }

    private func row(_ candidate: Candidate) -> some View {
        let offer = candidate.offer
        let mapID = "map:" + offer.map
        let city = catalog.entry(for: "area:" + offer.city)?.name ?? offer.city
        let place = catalog.entry(for: mapID)?.name ?? ""
        let location = offer.recruiter ? combined(combined(city, place), "征兵官") : combined(city, place)
        return Button { open(Route(id: mapID)) } label: {
            HStack(spacing: 8) {
                CharacterPortrait(entryID: CharacterPortrait.guideID(named: offer.name), size: 32, teammateID: offer.character)
                VStack(alignment: .leading, spacing: 3) {
                    Text(offer.name).font(CodexType.body.weight(.semibold)).foregroundStyle(Palette.blue)
                    Text("\(offer.career) · \(location) · \(offer.price == 0 ? "免费" : offer.price.formatted() + " G")")
                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    if !candidate.blockers.isEmpty {
                        Label(candidate.blockers.joined(separator: " · "), systemImage: "lock.fill")
                            .font(CodexType.small).foregroundStyle(Palette.gold)
                    }
                    if !candidate.checks.isEmpty {
                        Text(candidate.checks.joined(separator: " · ")).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}


struct GuildGuidePanes<Sidebar: View, Detail: View>: View {
    @Binding var compactDetail: Bool
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        WorkspaceLayout { proxy, regular in
            let size = proxy.size
            let fold = proxy.wikiActiveFoldFrame
            if let fold, !fold.isEmpty, fold.height > fold.width, fold.minX > 0, fold.maxX < size.width {
                HStack(spacing: 0) {
                    sidebar().frame(width: fold.minX)
                    Color.clear.frame(width: fold.width).accessibilityHidden(true)
                    detail().frame(width: size.width - fold.maxX)
                }
            } else if let fold, !fold.isEmpty, fold.width > fold.height, fold.minY > 0, fold.maxY < size.height {
                VStack(spacing: 0) {
                    detail().padding(.bottom, WikiPaneStyle.foldSpacing).frame(height: fold.minY)
                    Color.clear.frame(height: fold.height).accessibilityHidden(true)
                    sidebar().padding(.top, WikiPaneStyle.foldSpacing).frame(height: size.height - fold.maxY)
                }
            } else if regular && size.width >= 550 {
                HStack(spacing: 0) {
                    sidebar().frame(width: min(textSize.isAccessibilitySize ? 310 : 252, size.width * 0.40))
                    Divider()
                    detail()
                }
            } else if compactDetail {
                VStack(alignment: .leading, spacing: 0) {
                    Button("返回列表", systemImage: "chevron.backward") { compactDetail = false }
                        .padding(.horizontal, WikiPaneStyle.detailInset)
                        .frame(minHeight: 44)
                    detail()
                }
            } else {
                sidebar()
            }
        }
        .background(Palette.paper)
    }
}
