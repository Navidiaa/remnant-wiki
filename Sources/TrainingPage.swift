import SwiftUI

private struct TrainingSpot: Decodable, Sendable {
    let config, level, count, start, end, point: Int
    let name, map, place, marker, rules: String
    let rare: Bool
    struct Member: Decodable, Hashable {
        let squad, config, level: Int
        init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            squad = try values.decode(Int.self)
            config = try values.decode(Int.self)
            level = try values.decode(Int.self)
        }
    }
    let members: [Member]
    // main+0x26ef1b0, tables 12e–134. Neutral combat performance.
    func experience(rank: Int, allies: Int) -> Int {
        let unions = Set(members.map(\.squad)).count
        let gap = members.reduce(0) { $0 + $1.level } / max(1, members.count) - rank
        let levelRate = gap < -2 ? max(10, 100 + (gap + 2) * 10) : 100 + max(0, min(127, gap) - 2) * 3
        let diff = unions - allies
        let rate = diff < -2 ? min(130, 100 - (diff + 2) * 5) : max(20, 100 - max(0, diff - 2) * 10)
        let base = unions * 20 * (100 + max(0, unions - 2) * 5) / 100
        return base * rate / 100 * levelRate / 100
    }
    let defeatFlag: Int?
    let checks: [[MaterialProgressRules.ScriptTest]]

    static func reachable(_ progress: MaterialSaveProgress, rank: Int, ignoreRegion: Bool) -> [Self]? {
        guard let all else { return nil }
        let defeated = progress.flags.defeatedRareFlags
        var access: [String: Bool] = [:]
        return all.filter { spot in
            guard spot.start <= rank, rank <= spot.end, spot.level >= rank else { return false }
            if let flag = spot.defeatFlag, defeated.contains(flag) { return false }
            if access[spot.map] == nil {
                access[spot.map] = (ignoreRegion || !progress.maps.isLocked(spot.map))
                    && MaterialProgressRules.bundled.battleLocks(map: spot.map, progress: progress).isEmpty
            }
            return access[spot.map] == true && spot.checks.contains { branch in
                !branch.contains { $0.fails(progress.flags) }
            }
        }
    }

    static let all: [Self]? = {
        guard let url = Bundle.main.url(forResource: "training-spots", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Self].self, from: data)
    }()
}

private struct TrainingTarget: Identifiable {
    struct Key: Hashable {
        let name: String
        let level, count: Int
        let rare, onceOnly: Bool
    }
    let id: Key
    let spots: [TrainingSpot]
    var monster: String { "monster:\(spots[0].config)" }

    func summary(rank: Int, allies: Int, rows: [TrainingSpot]) -> String {
        let values = rows.map { $0.experience(rank: rank, allies: allies) }
        let low = values.min() ?? 0
        let high = values.max() ?? low
        let xp = low == high ? String(low) : "\(low)–\(high)"
        return "BR \(id.level)（约 +\(xp) EXP）· \(id.count) 只"
    }

    static func targets(_ spots: [TrainingSpot], minimum: Int, count: Int, includeOnce: Bool) -> [Self] {
        let active = spots.filter {
            $0.level >= minimum && (count == 0 || $0.count == count) && (includeOnce || $0.defeatFlag == nil)
        }
        let groups = Dictionary(grouping: active) {
            Key(name: $0.name, level: $0.level, count: $0.count, rare: $0.rare, onceOnly: $0.defeatFlag != nil)
        }
        return groups.map { key, rows in
            Self(id: key, spots: rows.sorted { ($0.map, $0.point) < ($1.map, $1.point) })
        }.sorted {
            if $0.id.count != $1.id.count { return $0.id.count < $1.id.count }
            if $0.id.level != $1.id.level { return $0.id.level > $1.id.level }
            return ($0.id.name, $0.monster) < ($1.id.name, $1.monster)
        }
    }
}

struct TrainingPage: View {
    let catalog: Catalog
    let allies: Int
    let openMonster: (String) -> Void
    let progress: MaterialSaveProgress?
    let close, refresh: () -> Void
    @AppStorage("training.levelGap") private var gap = 45
    @AppStorage("training.includeOnce") private var includeOnce = false
    @AppStorage("training.ignoreRegion") private var ignoreRegion = false
    @State private var enemyCount = 0
    @State private var showsSettings = false
    @State private var loadedSnapshot: UUID?
    @State private var reachable: [TrainingSpot]?
    @State private var selected: TrainingTarget.Key?
    @State private var compactDetail = false

    var body: some View {
        NavigationStack {
            Group {
                let rank = progress?.guildTasks?.battleRank
                if rank != nil, loadedSnapshot != progress?.snapshotID {
                    ProgressView("正在核对存档进度…")
                } else if let rank, let spots = reachable {
                    let targets = TrainingTarget.targets(spots, minimum: rank + gap, count: enemyCount,
                                                         includeOnce: includeOnce)
                    let target = targets.first { $0.id == selected } ?? targets.first
                    GuildGuidePanes(compactDetail: $compactDetail) {
                        sidebar(targets, current: target?.id, rank: rank)
                    } detail: {
                        if let target {
                            ScrollView {
                                TrainingMaps(target: target, rank: rank, allies: allies, catalog: catalog, openMonster: openMonster)
                                    .wikiOuterDetailNavigation(target.id, in: targets.map(\.id), select: select)
                                    .padding(WikiPaneStyle.detailInset)
                            }
                            .id(target.id)
                            .id(loadedSnapshot)
                        } else {
                            ContentUnavailableView("暂无符合条件的刷新点", systemImage: "map",
                                description: Text("存档 BR \(rank) · 需要怪物等级 ≥ \(rank + gap)"))
                        }
                    }
                } else if rank == nil {
                    ContentUnavailableView("请先读取存档", systemImage: "externaldrive",
                        description: Text("读取战斗等级后可查看练级地点。"))
                } else {
                    ContentUnavailableView("刷新点资料读取失败", systemImage: "map")
                }
            }
            .task(id: progress?.snapshotID) {
                guard let progress, let rank = progress.guildTasks?.battleRank else { return }
                let ignoreRegion = self.ignoreRegion
                let spots = await Task.detached(priority: .userInitiated) {
                    TrainingSpot.reachable(progress, rank: rank, ignoreRegion: ignoreRegion)
                }.value
                guard !Task.isCancelled else { return }
                reachable = spots
                loadedSnapshot = progress.snapshotID
            }
            .navigationTitle("练级地点")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", systemImage: "chevron.backward", action: close)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("练级设置", systemImage: "gearshape") { showsSettings = true }
                        .popover(isPresented: $showsSettings) {
                            VStack(alignment: .leading, spacing: 12) {
                                Toggle("包含一次性稀有怪", isOn: $includeOnce)
                                    .accessibilityHint("仅包含当前存档尚未击杀的目标")
                                Toggle("忽略地区限制", isOn: $ignoreRegion)
                                Divider()
                                Stepper("最低等级差  +\(gap)", value: $gap, in: 0...120)
                                    .monospacedDigit()
                                Slider(value: Binding(get: { Double(gap) }, set: { gap = Int($0) }),
                                       in: 0...120, step: 1)
                                    .accessibilityLabel("最低等级差")
                                if let rank = progress?.guildTasks?.battleRank {
                                    Text("存档 BR \(rank) · 怪物等级 ≥ \(rank + gap)")
                                        .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                                }
                                Button("恢复默认（45 级）") { gap = 45 }
                                    .disabled(gap == 45)
                            }
                            .frame(width: 246)
                            .padding(16)
                            .presentationCompactAdaptation(.popover)
                        }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新存档", systemImage: "arrow.clockwise", action: refresh)
                }
            }
        }
    }

    private func select(_ key: TrainingTarget.Key) {
        selected = key
        compactDetail = true
    }

    private func sidebar(_ targets: [TrainingTarget], current: TrainingTarget.Key?, rank: Int) -> some View {
        VStack(alignment: .leading, spacing: WikiPaneStyle.sidebarSpacing) {
            Text("存档 BR \(rank) · 目标 ≥ \(rank + gap)")
                .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            Picker("单场敌人数", selection: $enemyCount) {
                Text("全部").tag(0)
                ForEach(1...3, id: \.self) { count in
                    Text("\(count)只").tag(count)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: enemyCount) { _, _ in
                selected = nil
                compactDetail = false
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: WikiPaneStyle.sidebarSpacing) {
                    if targets.isEmpty {
                        Text("暂无匹配怪物，可调整数量或等级差。")
                            .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                            .padding(.vertical, 8)
                    }
                    ForEach(targets) { target in
                        Button { select(target.id) } label: {
                            HStack(spacing: 8) {
                                MonsterPortrait(config: target.monster, size: 36)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        Text(target.id.name).font(CodexType.body.weight(.semibold))
                                            .foregroundStyle(target.id.rare ? Palette.gold : Palette.ink)
                                        if target.id.onceOnly { MonsterMarkBadges(marks: .onceOnly) }
                                    }
                                    Text(target.summary(rank: rank, allies: allies, rows: target.spots))
                                        .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                }
                            }
                            .wikiSidebarRow(selected: target.id == current)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .id(enemyCount)
        }
        .padding(WikiPaneStyle.sidebarInset)
        .background(Palette.sidebar)
    }
}

private struct TrainingMaps: View {
    let target: TrainingTarget
    let rank, allies: Int
    let catalog: Catalog
    let openMonster: (String) -> Void
    private func groupDetail(_ rows: [TrainingSpot]) -> some View {
        var seen = Set<[TrainingSpot.Member]>()
        let variants = rows.filter { seen.insert($0.members).inserted }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(variants.indices, id: \.self) { i in
                    let row = variants[i]
                    VStack(alignment: .leading, spacing: 10) {
                        Text("\(row.place) · 刷新点 \(row.point)").font(CodexType.title)
                        Text("预计 BR 经验 +\(row.experience(rank: rank, allies: allies))").foregroundStyle(Palette.teal)
                        ForEach(row.members.indices, id: \.self) { j in
                            let member = row.members[j]
                            let key = "monster:\(member.config)"
                            Button { openMonster(key) } label: {
                                HStack {
                                    MonsterPortrait(config: key, size: 36)
                                    Text(catalog.entry(for: key)?.name ?? "未知怪物")
                                    Spacer()
                                    Text("第\(member.squad + 1)队 · BR \(member.level)")
                                    Image(systemName: "chevron.right")
                                }.frame(minHeight: 44)
                            }
                        }
                    }.wikiDetailCard()
                }
                Text("按我方 BR \(rank)、\(allies) 支小队，单组全灭估算。连锁、实际等级、伤害与倒地情况会影响结算。")
                    .foregroundStyle(Palette.secondaryInk)
            }.font(CodexType.body).padding(16)
        }.navigationTitle("群组详情")
    }

    @State private var selectedMap: String?
    @State private var selectedPoint = ""

    var body: some View {
        let groups = Dictionary(grouping: target.spots, by: \.map)
        let maps = groups.keys.sorted()
        let mapCode = selectedMap ?? target.spots[0].map
        let spots = groups[mapCode] ?? [target.spots[0]]
        let pins = Dictionary(grouping: spots.filter { !$0.marker.isEmpty }, by: \.marker)
            .mapValues { Set($0.map(\.config)) }
        let markers = pins.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let current = markers.contains(selectedPoint) ? selectedPoint : markers.first ?? ""
        VStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
            HStack {
                Text(target.id.name).font(CodexType.display)
                if target.id.onceOnly { MonsterMarkBadges(marks: .onceOnly) }
            }
            let rows = spots.filter { $0.marker == current }
            HStack {
                Text(target.summary(rank: rank, allies: allies, rows: rows)).font(CodexType.body)
                Spacer()
                NavigationLink {
                    groupDetail(rows)
                } label: {
                    Label("群组详情", systemImage: "person.3").fixedSize()
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(maps, id: \.self) { map in
                            if let rows = groups[map], let first = rows.first {
                                Button {
                                    selectedMap = map
                                    selectedPoint = ""
                                } label: {
                                    HStack {
                                        Text(first.place)
                                        MaterialProgressBadge(source: target.monster, map: map, markers: rows.map(\.marker))
                                    }
                                }
                                .buttonStyle(.plain)
                                .codexChip(active: spots[0].map == map)
                            }
                        }
                    }
                }
                if !markers.isEmpty {
                    AtlasMap(code: spots[0].map, filter: Set(markers), encounterConfigurations: pins,
                             selection: Binding(get: { current }, set: { selectedPoint = $0 }))
                        .id(spots[0].map)
                }
                let active = spots.filter { $0.marker == current }
                if let spot = active.first, !current.isEmpty {
                    Text("刷新点 \(spot.point) · 共 \(markers.count) 处").font(CodexType.label)
                }
                ForEach(Set(active.map(\.rules)).sorted().filter { !$0.isEmpty }, id: \.self) { rule in
                    Text(rule).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
                ForEach(Set(spots.filter { $0.marker.isEmpty }.map(\.point)).sorted(), id: \.self) { point in
                    Text("刷新点 \(point) · 暂无坐标").font(CodexType.small)
                }
            }.wikiDetailCard()
        }
    }
}
