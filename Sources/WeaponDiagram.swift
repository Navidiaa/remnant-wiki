import SwiftUI

struct WeaponDiagramGraph {
    static let game = Self(entries: book.weapons.entries, branches: book.weapons.branches)
    static let guide: Self = {
        let entries = book.query("select \(book.columns) from entry e where e.kind='武器'")
            .map(book.decode)
        let branches = book.query("""
            select r.id,previous.b,next.b from entry r
            join edge previous on previous.a=r.id and previous.label='强化前装备'
            join edge next on next.a=r.id and next.label='强化后装备'
            join entry a on a.id=previous.b and a.kind='武器'
            join entry b on b.id=next.b and b.kind='武器'
            where r.kind='强化路线' order by r.id,previous.b,next.b
            """).map { WeaponBranch(id: $0[0], source: $0[1], target: $0[2]) }
        return Self(entries: Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) }), branches: branches)
    }()

    let identity = UUID()
    let entries: [String: Entry]
    let outgoing: [String: [WeaponBranch]]
    let incoming: [String: [WeaponBranch]]

    private init(entries: [String: Entry], branches: [WeaponBranch]) {
        self.entries = entries
        outgoing = Dictionary(grouping: branches, by: \.source)
        incoming = Dictionary(grouping: branches, by: \.target)
    }

    func root(for id: String) -> Entry? {
        guard let current = entries[id], incoming[id] != nil || outgoing[id] != nil else { return nil }
        var candidates = [id]
        var visited: Set<String> = [id]
        var index = 0
        while index < candidates.count {
            let candidate = candidates[index]
            index += 1
            let previous = incoming[candidate, default: []]
            if previous.isEmpty, let root = entries[candidate] { return root }
            for branch in previous where visited.insert(branch.source).inserted {
                candidates.append(branch.source)
            }
        }
        return current
    }
}

struct WeaponBlueprint: Hashable {
    let id, name: String

    static let byBranch = Dictionary(grouping: book.query("""
        select d.a,e.id,e.name from relation_detail d join entry e on e.id=d.b
        where d.a glob 'recipe:improve:*' and d.label='消耗材料'
          and d.note glob '关键素材标记*' and e.name glob '武器配方[0-9]*'
        order by d.a,e.name,e.id
        """), by: { $0[0] }).mapValues { rows in rows.map { WeaponBlueprint(id: $0[1], name: $0[2]) } }
}

struct WeaponDiagram: View {

    private enum Acquisition: String, CaseIterable {
        case shop, drop, chest

        var title: String {
            switch self {
            case .shop: "商店直购"
            case .drop: "怪物掉落"
            case .chest: "宝箱"
            }
        }

        var icon: String {
            switch self {
            case .shop: "cart"
            case .drop: "pawprint.fill"
            case .chest: "shippingbox"
            }
        }

        var color: Color {
            switch self {
            case .shop: Palette.teal
            case .drop: Palette.blue
            case .chest: Palette.gold
            }
        }

        static let byWeapon = Dictionary(grouping: book.query("""
            with recorded(id,kind) as (
                select g.b,'shop' from edge g join entry e on e.id=g.a and e.kind='商店'
                where g.label='普通商品'
                union
                select s.item,'drop' from item_source s join entry e on e.id=s.target and e.kind='怪物'
                union
                select g.b,'chest' from edge g join entry e on e.id=g.a and e.kind='宝箱'
                where g.label='宝箱奖励'
            ), guide_sources as (
                select e.id,j.value->>1 as description from entry e,json_each(e.fields) j
                where e.kind='武器' and j.value->>0='取得方式与前身'
            ), sources(id,kind) as (
                select id,kind from recorded
                union select id,'shop' from guide_sources
                where description like '%商店购买%' or description like '%装备店购买%'
                union select id,'drop' from guide_sources
                where description like '%掉落%' and description not like '%通常%' and description not like '%形态%'
                union select id,'chest' from guide_sources where description like '%宝箱%'
            )
            select id,kind from sources
            union select g.a,s.kind from edge g join sources s on s.id=g.b where g.label='重制版同形态资料'
            union select g.b,s.kind from edge g join sources s on s.id=g.a where g.label='重制版同形态资料'
            """), by: { $0[0] }).mapValues { rows in Set(rows.compactMap { Acquisition(rawValue: $0[1]) }) }
    }

    let root: Entry
    let graph: WeaponDiagramGraph
    var focusedID: String?
    let open: (Route) -> Void
    @Environment(\.materialSaveProgress) private var progress
    @State private var otherRoutes: Node?
    @State private var otherRouteDestination: Route?
    @State private var viewport = CGSize.zero
    @State private var diagramPosition = ScrollPosition()

    @ScaledMetric(relativeTo: .body) private var nodeWidth: CGFloat = 164
    @ScaledMetric(relativeTo: .body) private var nodeHeight: CGFloat = 74
    @ScaledMetric(relativeTo: .caption) private var blueprintWidth: CGFloat = 138
    @ScaledMetric(relativeTo: .caption) private var blueprintSpacing: CGFloat = 44
    private let columnGap: CGFloat = 48
    private let rowGap: CGFloat = 22
    private let margin: CGFloat = 24

    private struct LayoutKey: Equatable {
        let graph: UUID
        let root: String
        let nodeWidth, nodeHeight, blueprintWidth, blueprintSpacing: CGFloat
    }

    // The viewport and scroll position do not affect node or edge coordinates.
    private final class LayoutCache {
        var key: LayoutKey?
        var diagram: Diagram?

        func diagram(for key: LayoutKey, compute: () -> Diagram) -> Diagram {
            if self.key == key, let diagram { return diagram }
            let result = compute()
            self.key = key
            diagram = result
            return result
        }
    }

    @State private var layoutCache = LayoutCache()

    var body: some View {
        let key = LayoutKey(graph: graph.identity, root: root.id, nodeWidth: nodeWidth, nodeHeight: nodeHeight,
                            blueprintWidth: blueprintWidth, blueprintSpacing: blueprintSpacing)
        let diagram = layoutCache.diagram(for: key, compute: layout)
        let visibleHeight = focusedID == nil ? diagram.size.height : min(diagram.size.height, max(300, nodeHeight + margin * 2))
        let shown = Acquisition.allCases.filter { kind in diagram.nodes.contains { $0.sources.contains(kind) } }
        return VStack(alignment: .leading, spacing: 8) {
            if !shown.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { acquisitionLegend(shown) }
                    VStack(alignment: .leading, spacing: 4) { acquisitionLegend(shown) }
                }
            }
            diagramScroll(diagram, scrollsVertically: diagram.size.height > visibleHeight)
                .frame(height: visibleHeight)
                .scrollPosition($diagramPosition)
                .onScrollGeometryChange(for: CGSize.self, of: \.containerSize) { _, size in
                    viewport = size
                    centerCurrentNode(in: diagram, viewport: size)
                }
                .onChange(of: focusedID) { _, _ in
                    centerCurrentNode(in: diagram, viewport: viewport)
                }
        }
    }

    private func acquisitionLegend(_ sources: [Acquisition]) -> some View {
        ForEach(sources, id: \.self) { source in
            Label(source.title, systemImage: source.icon)
                .font(CodexType.small)
                .foregroundStyle(source.color)
        }
    }

    private func diagramScroll(_ diagram: Diagram, scrollsVertically: Bool) -> some View {
        ScrollView(scrollsVertically ? [.horizontal, .vertical] : .horizontal) {
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    for edge in diagram.arrows {
                        draw(edge, in: context)
                    }
                }
                .accessibilityHidden(true)
                ForEach(diagram.nodes) { node in
                    let selected = node.id == (focusedID ?? root.id)
                    Button { open(Route(id: node.id)) } label: {
                        HStack(spacing: 8) {
                            WeaponThumbnail(entryID: node.id, size: 28,
                                            fallbackSymbol: node.weapon.equipmentFamily == "盾牌" ? "shield" : "hammer")
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(EquipmentSpecialEffects.markedName(node.weapon.name, id: node.id))
                                        .font(CodexType.body.weight(.semibold))
                                        .foregroundStyle(Palette.weaponName(node.id, fallback: selected ? Palette.blue : Palette.ink))
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(3)
                                    if let direction = node.weapon.weaponArtDirection {
                                        WeaponArtDirectionBadges(direction: direction)
                                    }
                                    MaterialProgressBadge(equipment: node.id)
                                        .accessibilityHidden(true)
                                }
                                if !node.sources.isEmpty {
                                    HStack(spacing: 7) {
                                        ForEach(Acquisition.allCases.filter(node.sources.contains), id: \.self) { source in
                                            Image(systemName: source.icon).foregroundStyle(source.color)
                                        }
                                    }
                                    .font(CodexType.label)
                                    .accessibilityHidden(true)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: nodeWidth, height: nodeHeight, alignment: .leading)
                        .background(selected ? Palette.selection : Palette.card, in: .rect(cornerRadius: 8))
                        .codexOutline(selected: selected)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(node.weapon.name)
                    .accessibilityValue(nodeAccessibilityValue(node))
                    .accessibilityHint("打开武器详情")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("weapon-diagram-node-" + node.id)
                    .position(node.center)
                    if !node.otherTargets.isEmpty {
                        Button { otherRoutes = node } label: {
                            Label(node.otherTargets.count.formatted(), systemImage: "arrow.uturn.left")
                                .font(CodexType.label)
                                .foregroundStyle(node.otherTargets.contains { !$0.blueprints.isEmpty } ? Palette.gold : Palette.secondaryInk)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(Palette.goldWash, in: .capsule)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(node.weapon.name)的其他派生，共 \(node.otherTargets.count) 条")
                        .position(x: node.center.x + nodeWidth / 2 - 14, y: node.center.y - nodeHeight / 2 - 2)
                    }
                }
                ForEach(diagram.blueprintTags) { tag in
                    blueprintButton(tag.blueprint, from: tag.from, to: tag.to, hasOrdinaryRoute: tag.hasOrdinaryRoute) {
                        open(Route(id: tag.blueprint.id))
                    }
                    .frame(width: blueprintWidth)
                    .position(tag.position)
                }
            }
            .frame(width: diagram.size.width, height: diagram.size.height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Palette.sidebar, in: .rect(cornerRadius: 10))
        .clipShape(.rect(cornerRadius: 10))
        .codexOutline(radius: 10)
        .accessibilityIdentifier("weapon-diagram")
        .sheet(item: $otherRoutes, onDismiss: {
            if let route = otherRouteDestination {
                otherRouteDestination = nil
                open(route)
            }
        }) { node in
            NavigationStack {
                List(node.otherTargets) { target in
                    VStack(alignment: .leading, spacing: 2) {
                        Button {
                            selectOtherRoute(target.id)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Palette.referenceTitle(target.weapon.name, id: target.id)
                                MaterialProgressBadge(equipment: target.id)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if target.hasOrdinaryRoute && !target.blueprints.isEmpty {
                            Label("普通强化", systemImage: "arrow.right")
                                .font(CodexType.label)
                                .foregroundStyle(Palette.secondaryInk)
                        }
                        ForEach(target.blueprints, id: \.id) { blueprint in
                            blueprintButton(blueprint, from: node.weapon.name, to: target.weapon.name,
                                            hasOrdinaryRoute: target.hasOrdinaryRoute) {
                                selectOtherRoute(blueprint.id)
                            }
                        }
                    }
                }
                .navigationTitle("其他派生")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { otherRoutes = nil }
                    }
                }
            }
        }
    }

    private func nodeAccessibilityValue(_ node: Node) -> String {
        var values = Acquisition.allCases.filter(node.sources.contains).map(\.title)
        if let direction = node.weapon.weaponArtDirection { values.insert(direction.title, at: 0) }
        if let progress {
            let reasons = MaterialProgressRules.bundled.locks(equipment: node.id, progress: progress)
            values.append(contentsOf: MaterialProgressRules.LockReason.allCases.filter(reasons.contains).map(\.title))
        }
        return values.joined(separator: "、")
    }

    private func selectOtherRoute(_ id: String) {
        otherRouteDestination = Route(id: id)
        otherRoutes = nil
    }

    private func blueprintButton(_ blueprint: WeaponBlueprint, from: String, to: String, hasOrdinaryRoute: Bool,
                                 action: @escaping () -> Void) -> some View {
        let label = (hasOrdinaryRoute ? "捷径需" : "需") + blueprint.name
        return Button(action: action) {
            Label(label, systemImage: "lock.fill")
                .font(CodexType.label)
                .foregroundStyle(Palette.gold)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Palette.goldWash, in: .capsule)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(from)到\(to)，\(label)")
        .accessibilityHint("查看配方获取地点")
    }

    private func centerCurrentNode(in diagram: Diagram, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0,
              let focusedID, let node = diagram.nodes.first(where: { $0.id == focusedID }) else { return }
        let x = min(max(0, node.center.x - viewport.width / 2), max(0, diagram.size.width - viewport.width))
        let y = min(max(0, node.center.y - viewport.height / 2), max(0, diagram.size.height - viewport.height))
        diagramPosition.scrollTo(point: CGPoint(x: x, y: y))
    }

    private struct Node: Identifiable {
        let weapon: Entry
        let center: CGPoint
        let otherTargets: [OtherTarget]
        var sources: Set<Acquisition> { Acquisition.byWeapon[id, default: []] }
        var id: String { weapon.id }
    }

    private struct OtherTarget: Identifiable {
        let weapon: Entry
        let blueprints: [WeaponBlueprint]
        let hasOrdinaryRoute: Bool
        var id: String { weapon.id }
    }

    private struct Connection: Hashable {
        let from, to: String
    }

    private struct Arrow {
        let start, end: CGPoint
        let requiresBlueprint: Bool
        let rail: CGPoint?
    }

    private struct BlueprintTag: Identifiable {
        let edge: Connection
        let blueprint: WeaponBlueprint
        let from, to: String
        let hasOrdinaryRoute: Bool
        let position: CGPoint
        var id: [String] { [edge.from, edge.to, blueprint.id] }
    }

    private struct Diagram {
        let nodes: [Node]
        let arrows: [Arrow]
        let blueprintTags: [BlueprintTag]
        let size: CGSize
    }

    private func layout() -> Diagram {
        var columns = [[root.id]]
        var depth = [root.id: 0]
        var connections: [Connection] = []
        var seenConnections = Set<Connection>()
        var blueprints: [Connection: [WeaponBlueprint]] = [:]
        var ordinary = Set<Connection>()
        var level = 0
        while level < columns.count {
            var next: [String] = []
            for id in columns[level] {
                for branch in graph.outgoing[id, default: []] {
                    let connection = Connection(from: id, to: branch.target)
                    if seenConnections.insert(connection).inserted { connections.append(connection) }
                    if let requirements = WeaponBlueprint.byBranch[branch.id] {
                        for blueprint in requirements where !blueprints[connection, default: []].contains(blueprint) {
                            blueprints[connection, default: []].append(blueprint)
                        }
                    } else {
                        ordinary.insert(connection)
                    }
                    guard depth[branch.target] == nil else { continue }
                    depth[branch.target] = level + 1
                    next.append(branch.target)
                }
            }
            if !next.isEmpty { columns.append(next) }
            level += 1
        }

        let rows = columns.map(\.count).max() ?? 1
        let forward = connections.filter { depth[$0.to, default: 0] > depth[$0.from, default: 0] }
        let blueprintEdges = forward.filter { blueprints[$0] != nil }
        let ordinaryEdges = forward.filter(ordinary.contains)
        let mixedStarts = Set(blueprintEdges.map(\.from)).intersection(ordinaryEdges.map(\.from))
        let mixedEnds = Set(blueprintEdges.map(\.to)).intersection(ordinaryEdges.map(\.to))
        let portOffset = min(20, nodeHeight / 3)
        let railSpacing = max(36, blueprintSpacing)
        let tagSideGap: CGFloat = 36
        let labeled = Dictionary(grouping: blueprintEdges, by: \.from)
        let labelCounts = labeled.mapValues { edges in
            edges.reduce(0) { $0 + blueprints[$1, default: []].count }
        }
        let labelHeight = CGFloat(labelCounts.values.max() ?? 0) * blueprintSpacing
            + (mixedStarts.isEmpty ? 0 : railSpacing)
        let rowHeight = max(nodeHeight, labelHeight)
        let rowStep = rowHeight + rowGap
        var columnOffsets: [CGFloat] = []
        var horizontalOffset = margin
        for column in columns {
            columnOffsets.append(horizontalOffset)
            let gap = column.contains { labeled[$0] != nil } ? blueprintWidth + tagSideGap * 2 : columnGap
            horizontalOffset += nodeWidth + gap
        }
        let returning = Dictionary(grouping: connections.filter {
            depth[$0.to, default: 0] <= depth[$0.from, default: 0]
        }, by: \.from)
        let nodes = columns.enumerated().flatMap { column, ids in
            let inset = min(CGFloat(rows - ids.count) * rowStep / 2, rowStep)
            return ids.enumerated().compactMap { row, id -> Node? in
                guard let weapon = graph.entries[id] else { return nil }
                let center = CGPoint(
                    x: columnOffsets[column] + nodeWidth / 2,
                    y: margin + rowHeight / 2 + CGFloat(row) * rowStep + inset
                )
                let otherTargets = returning[id, default: []].compactMap { connection in
                    graph.entries[connection.to].map {
                        OtherTarget(weapon: $0, blueprints: blueprints[connection, default: []],
                                    hasOrdinaryRoute: ordinary.contains(connection))
                    }
                }
                return Node(weapon: weapon, center: center, otherTargets: otherTargets)
            }
        }
        let centers = Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.center) })
        let nodeBottom = margin + CGFloat(rows) * rowStep - rowGap
        let blueprintTags = nodes.flatMap { node -> [BlueprintTag] in
            let edges = labeled[node.id, default: []]
            let laneOffset = mixedStarts.contains(node.id) ? -portOffset : 0
            let labels = edges.flatMap { edge in
                blueprints[edge, default: []].map { (edge, $0) }
            }
            return labels.enumerated().compactMap { index, label in
                let (edge, blueprint) = label
                guard let target = graph.entries[edge.to] else { return nil }
                let offset = (CGFloat(index) - CGFloat(labels.count - 1) / 2) * blueprintSpacing
                return BlueprintTag(edge: edge, blueprint: blueprint, from: node.weapon.name, to: target.name,
                                    hasOrdinaryRoute: ordinary.contains(edge),
                                    position: CGPoint(x: node.center.x + nodeWidth / 2 + tagSideGap + blueprintWidth / 2,
                                                      y: node.center.y + offset + laneOffset))
            }
        }
        let tagsByEdge = Dictionary(grouping: blueprintTags, by: \.edge)
        let arrows = forward.flatMap { edge -> [Arrow] in
            guard let from = centers[edge.from], let to = centers[edge.to] else { return [] }
            let startX = from.x + nodeWidth / 2
            let endX = to.x - nodeWidth / 2 - 3
            let tags = tagsByEdge[edge, default: []]
            let startOffset = mixedStarts.contains(edge.from) ? portOffset : 0
            let endOffset = mixedEnds.contains(edge.to) ? portOffset : 0
            var routes = tags.map { tag in
                Arrow(start: CGPoint(x: startX, y: from.y - startOffset),
                      end: CGPoint(x: endX, y: to.y - endOffset),
                      requiresBlueprint: true, rail: tag.position)
            }
            if ordinary.contains(edge) {
                let rail = tags.last.map { tag in
                    CGPoint(x: tag.position.x, y: tag.position.y + railSpacing)
                }
                routes.insert(Arrow(start: CGPoint(x: startX, y: from.y + startOffset),
                                    end: CGPoint(x: endX, y: to.y + endOffset),
                                    requiresBlueprint: false, rail: rail), at: 0)
            }
            return routes
        }
        return Diagram(nodes: nodes, arrows: arrows, blueprintTags: blueprintTags, size: CGSize(
            width: (columnOffsets.last ?? margin) + nodeWidth + margin,
            height: nodeBottom + margin
        ))
    }

    private func draw(_ arrow: Arrow, in context: GraphicsContext) {
        let color = arrow.requiresBlueprint ? Palette.gold : Palette.secondaryInk.opacity(0.75)
        let line = Path { path in
            path.move(to: arrow.start)
            var previous = arrow.start
            var points = [arrow.end]
            if let rail = arrow.rail {
                points.insert(contentsOf: [
                    CGPoint(x: rail.x - blueprintWidth / 2, y: rail.y),
                    CGPoint(x: rail.x + blueprintWidth / 2, y: rail.y)
                ], at: 0)
            }
            for point in points {
                let midX = (previous.x + point.x) / 2
                path.addCurve(to: point,
                              control1: CGPoint(x: midX, y: previous.y),
                              control2: CGPoint(x: midX, y: point.y))
                previous = point
            }
        }
        context.stroke(line, with: .color(color), style: StrokeStyle(
            lineWidth: 1.5, lineCap: .round, dash: arrow.requiresBlueprint ? [4, 4] : []
        ))
        let head = Path { path in
            path.move(to: arrow.end)
            path.addLine(to: CGPoint(x: arrow.end.x - 7, y: arrow.end.y - 4))
            path.addLine(to: CGPoint(x: arrow.end.x - 7, y: arrow.end.y + 4))
            path.closeSubpath()
        }
        context.fill(head, with: .color(color))
    }
}
