import SwiftUI

struct WeaponPlanSelection {
    struct Endpoints: Equatable {
        var start, end: String
    }

    var endpoints: Endpoints
    var routeID: [String]?
}

struct WeaponDiagramPlannerCard: View {
    let root: Entry
    let graph: WeaponDiagramGraph
    let focusedID: String?
    @Binding var savedSelection: WeaponPlanSelection?
    let open: (Route) -> Void
    @Environment(\.openShoppingPage) private var openShoppingPage
    @State private var viewShoppingAfterDismiss = false
    @State private var showsPlanner = false
    @State private var destination: Route?

    private var selection: Binding<WeaponPlanSelection> {
        Binding(
            get: { savedSelection ?? WeaponPlanSelection(endpoints: .init(start: root.id, end: focusedID ?? root.id)) },
            set: { savedSelection = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("派生图").font(CodexType.title).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    WikiHaptics.selection()
                    showsPlanner = true
                } label: {
                    Label("算材料", systemImage: "list.bullet.rectangle").codexChip()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("weapon-material-calculator")
            }
            WeaponDiagram(root: root, graph: graph, focusedID: focusedID, open: open)
                .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showsPlanner, onDismiss: {
            if viewShoppingAfterDismiss {
                viewShoppingAfterDismiss = false
                openShoppingPage()
            } else if let destination {
                self.destination = nil
                open(destination)
            }
        }) {
            NavigationStack {
                ScrollView {
                    WeaponMaterialPlanner(root: root, graph: graph, selection: selection) { route in
                        destination = route
                        showsPlanner = false
                    }
                    .padding(16)
                }
                .background(Palette.paper)
                .navigationTitle("算材料")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showsPlanner = false }
                    }
                    ShoppingShortcut()
                }
            }
            .environment(\.openShoppingPage, OpenShoppingPageAction {
                viewShoppingAfterDismiss = true
                showsPlanner = false
            })
            .presentationDetents([.medium, .large])
        }
    }
}

private struct WeaponPlanRoute: Identifiable {
    let steps: [WeaponBranch]
    let requiresBlueprint: Bool
    var id: [String] { steps.map(\.id) }

    static let matchedRecipes = Dictionary(grouping: book.query("""
        select a,b from edge where label='重制版对应配方' and a glob 'guide:强化路线:*'
        """), by: { $0[0] }).compactMapValues { rows in rows.count == 1 ? rows[0][1] : nil }

    static func recipeID(_ step: WeaponBranch) -> String? {
        step.id.hasPrefix("recipe:improve:") ? step.id : matchedRecipes[step.id]
    }

    static func requiresBlueprint(_ step: WeaponBranch) -> Bool {
        recipeID(step).flatMap { WeaponBlueprint.byBranch[$0] } != nil
    }
}

private extension WeaponDiagramGraph {
    func reachable(from start: String) -> [Entry] {
        var ids = [start]
        var seen: Set<String> = [start]
        var index = 0
        while index < ids.count {
            for branch in outgoing[ids[index], default: []] where seen.insert(branch.target).inserted {
                ids.append(branch.target)
            }
            index += 1
        }
        return ids.compactMap { entries[$0] }
    }

    struct SearchState: Hashable {
        let weapon: String
        let usesBlueprint: Bool
    }

    func plan(from start: String, to end: String, withBlueprint: Bool) -> (routes: [WeaponPlanRoute], limited: Bool) {
        guard start != end else { return ([], false) }
        let goal = SearchState(weapon: end, usesBlueprint: false)
        var queue = [goal]
        var distances = [goal: 0]
        var index = 0
        while index < queue.count {
            let state = queue[index]
            index += 1
            for branch in incoming[state.weapon, default: []] {
                let isBlueprint = WeaponPlanRoute.requiresBlueprint(branch)
                if isBlueprint && !withBlueprint { continue }
                let predecessor = SearchState(weapon: branch.source, usesBlueprint: state.usesBlueprint || isBlueprint)
                guard distances[predecessor] == nil else { continue }
                distances[predecessor] = distances[state, default: 0] + 1
                queue.append(predecessor)
            }
        }
        guard distances[SearchState(weapon: start, usesBlueprint: withBlueprint)] != nil else { return ([], false) }

        var result: [WeaponPlanRoute] = []
        var path: [WeaponBranch] = []
        var seen: Set<String> = [start]
        var visited = 0
        let limit = 12
        let visitLimit = 12_000

        func visit(_ weapon: String, needsBlueprint: Bool) {
            guard result.count <= limit, visited < visitLimit else { return }
            visited += 1
            if weapon == end {
                if !needsBlueprint { result.append(WeaponPlanRoute(steps: path, requiresBlueprint: withBlueprint)) }
                return
            }
            let candidates = outgoing[weapon, default: []].compactMap { branch -> (WeaponBranch, Bool, Int)? in
                guard !seen.contains(branch.target) else { return nil }
                let isBlueprint = WeaponPlanRoute.requiresBlueprint(branch)
                guard withBlueprint || !isBlueprint else { return nil }
                let stillNeeded = needsBlueprint && !isBlueprint
                let normalDistance = distances[SearchState(weapon: branch.target, usesBlueprint: false)]
                let blueprintDistance = distances[SearchState(weapon: branch.target, usesBlueprint: true)]
                let distance = stillNeeded ? blueprintDistance : [normalDistance, blueprintDistance].compactMap { $0 }.min()
                return distance.map { (branch, stillNeeded, $0) }
            }.sorted { $0.2 < $1.2 }
            for (branch, stillNeeded, _) in candidates {
                guard result.count <= limit, visited < visitLimit else { break }
                path.append(branch)
                seen.insert(branch.target)
                visit(branch.target, needsBlueprint: stillNeeded)
                seen.remove(branch.target)
                path.removeLast()
            }
        }
        visit(start, needsBlueprint: withBlueprint)
        return (Array(result.prefix(limit)).sorted { $0.steps.count < $1.steps.count },
                result.count > limit || visited >= visitLimit)
    }
}

private struct WeaponPlanSummary {
    struct Item: Identifiable {
        let id, name: String
    }

    struct Material: Identifiable {
        var id: String { item.id }
        let item: Item
        var quantity = 0
        var missingQuantity = false
    }

    var materials: [Material] = []
    var requirements: [Item] = []
    var cost = 0
    var unknownCosts = 0
    var unknownMaterials = 0

    init(steps: [WeaponBranch]) {
        var inputs: [String: Material] = [:]
        var required: [String: Item] = [:]
        for step in steps {
            let recipeID = WeaponPlanRoute.recipeID(step)
            let details = book.get(step.id)
            let price = details.map { $0.kind == "强化路线" ? $0.value("改造费用（金）") : $0.value("费用") }
            if let price = price.flatMap({ Int($0.replacingOccurrences(of: ",", with: "")) }) {
                cost += price
            } else {
                unknownCosts += 1
            }
            guard let recipeID else {
                unknownMaterials += 1
                continue
            }
            let blueprints = Set(WeaponBlueprint.byBranch[recipeID, default: []].map(\.id))
            let records = book.query("""
                select item.id,item.name,g.label,coalesce(d.amount,'')
                from edge g join entry item on item.id=g.b left join relation_detail d using(a,b,label)
                where g.a=? and g.label in ('消耗材料','需持有贵重物品')
                """, [recipeID])
            for row in records {
                let item = Item(id: row[0], name: row[1])
                if row[2] == "需持有贵重物品" || blueprints.contains(item.id) {
                    required[item.id] = item
                } else if let amount = Int(row[3]) {
                    inputs[item.id, default: Material(item: item)].quantity += amount
                } else {
                    inputs[item.id, default: Material(item: item)].missingQuantity = true
                }
            }
        }
        materials = inputs.values.sorted { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        requirements = required.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

struct WeaponMaterialPlanner: View {
    let root: Entry
    let graph: WeaponDiagramGraph
    @Binding var selection: WeaponPlanSelection
    let open: (Route) -> Void
    @State private var ordinary: [WeaponPlanRoute] = []
    @State private var blueprint: [WeaponPlanRoute] = []
    @State private var hasMoreRoutes = false
    @State private var summary: WeaponPlanSummary?

    private var selectedRoute: WeaponPlanRoute? {
        let choices = ordinary + blueprint
        return choices.first { $0.id == selection.routeID } ?? choices.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            plannerCard("武器选择") {
                weaponMenu("起始武器", current: selection.endpoints.start, options: graph.reachable(from: root.id)) { start in
                    let end = graph.reachable(from: start).contains { $0.id == selection.endpoints.end }
                        ? selection.endpoints.end : start
                    selection = WeaponPlanSelection(endpoints: .init(start: start, end: end))
                }
                Divider()
                weaponMenu("最终武器", current: selection.endpoints.end, options: graph.reachable(from: selection.endpoints.start)) { end in
                    selection = WeaponPlanSelection(endpoints: .init(start: selection.endpoints.start, end: end))
                }
            }
            if selection.endpoints.start != selection.endpoints.end {
                if let route = selectedRoute {
                    routeDetails(route)
                } else {
                    plannerCard("强化路线") {
                        Text(hasMoreRoutes ? "路线分支较多，可以选一件中间武器分段计算。" : "没有可用的强化路线。")
                            .foregroundStyle(Palette.secondaryInk)
                    }
                }
            }
        }
        .font(CodexType.body)
        .onChange(of: selection.endpoints, initial: true) { _, endpoints in
            let normal = graph.plan(from: endpoints.start, to: endpoints.end, withBlueprint: false)
            let gated = graph.plan(from: endpoints.start, to: endpoints.end, withBlueprint: true)
            ordinary = normal.routes
            blueprint = gated.routes
            hasMoreRoutes = normal.limited || gated.limited
        }
        .onChange(of: selectedRoute?.id, initial: true) { _, _ in
            summary = selectedRoute.map { WeaponPlanSummary(steps: $0.steps) }
        }
    }

    private func plannerCard<Content: View>(_ title: String, shoppingItems: [ShoppingItem] = [],
                                           incompleteSteps: Int = 0, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(CodexType.title).accessibilityAddTraits(.isHeader)
                if !shoppingItems.isEmpty {
                    Spacer()
                    ShoppingAddButton(items: shoppingItems, incompleteSteps: incompleteSteps)
                }
            }.padding(.bottom, 2)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .codexOutline(radius: 12)
    }

    private func weaponMenu(_ title: String, current: String, options: [Entry], select: @escaping (String) -> Void) -> some View {
        WikiDropdown(title: title) {
            menuLabel(title, value: graph.entries[current].map { Palette.referenceTitle($0.name, id: $0.id) } ?? Text("-"))
        } rows: { choose in
            ForEach(options) { weapon in
                WikiDropdownRow(title: weapon.name, selected: current == weapon.id) {
                    choose { select(weapon.id) }
                }
            }
        }
    }

    private func routeName(_ route: WeaponPlanRoute) -> String {
        let choices = route.requiresBlueprint ? blueprint : ordinary
        let number = (choices.firstIndex { $0.id == route.id } ?? 0) + 1
        let type = route.requiresBlueprint ? "图纸路线" : "普通强化"
        return "\(type) \(number) · \(route.steps.count) 步"
    }

    private func routeMenu(_ route: WeaponPlanRoute) -> some View {
        WikiDropdown(title: "强化路线") {
            menuLabel(value: Text(routeName(route)))
        } rows: { choose in
            ForEach(ordinary + blueprint) { option in
                let intermediate = option.steps.dropLast().first.flatMap { graph.entries[$0.target]?.name }
                WikiDropdownRow(title: combined(routeName(option), intermediate.map { "经" + $0 } ?? ""),
                                selected: option.id == route.id) {
                    choose { selection.routeID = option.id }
                }
            }
        }
    }

    private func menuLabel(_ title: String? = nil, value: Text) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).font(CodexType.label).foregroundStyle(Palette.secondaryInk) }
                value.font(CodexType.body.weight(.semibold))
            }
            Spacer(minLength: 6)
            Image(systemName: "chevron.down").font(CodexType.label).foregroundStyle(Palette.blue)
        }
        .padding(.vertical, 2)
        .frame(minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func routeDetails(_ route: WeaponPlanRoute) -> some View {
        plannerCard("强化路线") {
            HStack(spacing: 6) {
                routeMenu(route)
                if let summary {
                    MaterialProgressBadge(materials: summary.materials.map(\.id), requirements: summary.requirements.map(\.id))
                }
            }
            if hasMoreRoutes {
                Text("每类最多列出 12 条路线。").font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            }
            Divider()
            DisclosureGroup("强化步骤") {
                ForEach(route.steps) { step in
                    HStack(spacing: 4) {
                        Palette.referenceTitle(graph.entries[step.source]?.name ?? "", id: step.source)
                        Image(systemName: "arrow.right")
                        Palette.referenceTitle(graph.entries[step.target]?.name ?? "", id: step.target)
                    }
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                }
            }.font(CodexType.small)
            if let summary {
                Text((summary.unknownCosts == 0 ? "总费用 " : "已知费用 ") + summary.cost.formatted() + " G")
                    .font(CodexType.body.weight(.semibold))
                if summary.unknownCosts > 0 {
                    Text("\(summary.unknownCosts) 步费用未收录").foregroundStyle(Palette.secondaryInk)
                }
            }
        }
        if let summary {
            if !summary.requirements.isEmpty {
                plannerCard("图纸与改造卷") {
                    ForEach(summary.requirements) { item in itemRow(item, isRequirement: true) }
                }
            }
            let shoppingItems = summary.materials.map {
                ShoppingItem(id: $0.id, name: $0.item.name, quantity: $0.quantity, unknown: $0.missingQuantity)
            } + summary.requirements.map {
                ShoppingItem(id: $0.id, name: $0.name, quantity: 1, prerequisite: true)
            }
            plannerCard("素材汇总", shoppingItems: shoppingItems, incompleteSteps: summary.unknownMaterials) {
                if summary.unknownMaterials > 0 {
                    Text("\(summary.unknownMaterials) 步素材未收录").foregroundStyle(Palette.secondaryInk)
                } else if summary.materials.isEmpty {
                    Text("这条路线无需消耗素材。").foregroundStyle(Palette.secondaryInk)
                }
                ForEach(summary.materials) { material in
                    let amount = material.quantity > 0 ? "×\(material.quantity)" : ""
                    let note = material.missingQuantity ? "数量未收录" : ""
                    itemRow(material.item, detail: combined(amount, note))
                }
            }
        }
    }

    private func itemRow(_ item: WeaponPlanSummary.Item, detail: String = "", isRequirement: Bool = false) -> some View {
        Button {
            open(Route(id: item.id))
        } label: {
            HStack(spacing: 6) {
                ReferenceItemTitle(title: item.name, id: item.id, fallback: Palette.blue)
                MaterialLimitBadge(item: item.id)
                if isRequirement {
                    MaterialProgressBadge(materials: [], requirements: [item.id])
                } else {
                    MaterialProgressBadge(item: item.id)
                }
                if !detail.isEmpty { Text(detail).monospacedDigit().foregroundStyle(Palette.ink) }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(CodexType.label).foregroundStyle(Palette.blue)
            }
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
