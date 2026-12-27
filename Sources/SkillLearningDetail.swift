import SwiftUI

private enum SectionTab: String, CaseIterable {
    case overview = "总览", weapon = "战斗技能", magic = "法术技能", item = "道具技能", blueArt = "青天技", career = "职业"

    func includes(_ category: Int) -> Bool {
        switch self {
        case .overview: true
        case .weapon: category < 14
        case .magic: (14...20).contains(category)
        case .item: category > 20
        case .blueArt, .career: false
        }
    }
}
struct SkillLearningDetail: View {
    let snapshot: UUID
    let member: Int
    let progress: SkillProgress

    private struct Selection: Hashable {
        let snapshot: UUID
        let member: Int
    }
    @State private var cachedSnapshot: UUID?
    @State private var cache: [Int: SkillLearningProfile] = [:]
    @State private var failed: Selection?
    @State private var tab = SectionTab.overview

    var body: some View {
        let selection = Selection(snapshot: snapshot, member: member)
        VStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
            Picker("技能分类", selection: $tab) {
                ForEach(SectionTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if tab == .career {
                CareerProgressDetail(progress: progress).id(selection)
            } else if cachedSnapshot == snapshot, let profile = cache[member] {
                SkillProfileContent(profile: profile, tab: tab)
                    .id(selection)
            } else if failed == selection {
                ContentUnavailableView("技能资料无法读取", systemImage: "book.closed")
            } else {
                ProgressView("正在读取技能进度…")
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .wikiDetailCard()
            }
        }
        .task(id: selection) {
            if cachedSnapshot != snapshot {
                cache = [:]
                cachedSnapshot = snapshot
                failed = nil
            }
            guard cache[member] == nil else { return }
            let profile = await SkillLearningProfile.load(progress)
            guard !Task.isCancelled else { return }
            if let profile { cache[member] = profile }
            else { failed = selection }
        }
    }
}

private struct SkillProfileContent: View {
    let profile: SkillLearningProfile
    let tab: SectionTab
    private var progress: SkillProgress { profile.progress }
    private var guide: SkillLearningGuide { profile.guide }
    @State private var route: Int?
    private let ranks = ["", "Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: WikiPaneStyle.detailSpacing) {
            switch tab {
            case .weapon:
                ForEach(profile.styles) { card in
                    WeaponStyleCard(card: card, guide: guide, progress: progress)
                }
                if profile.styles.isEmpty { Text("尚未开启武技持法").foregroundStyle(Palette.secondaryInk) }
            case .overview:
                nextSkill
                categoryExperience
                acquired
            case .blueArt:
                blueArtCards
            case .career:
                EmptyView()
            case .magic, .item:
                let routes = profile.routes.filter(tab.includes)
                ForEach(routes, id: \.self) { id in schoolCard(id) }
                if routes.isEmpty { Text("尚未开启此类技能").foregroundStyle(Palette.secondaryInk) }
            }
        }
    }

    private func category(_ id: Int) -> String { SkillLearningGuide.names[id] }

    @ViewBuilder private var blueArtCards: some View {
        if BlueArtLearning.bundled.isEmpty {
            ContentUnavailableView("青天技资料无法读取", systemImage: "book.closed")
        } else if profile.blueArts.isEmpty {
            ContentUnavailableView("暂无可学习的青天技", systemImage: "bolt.fill")
        } else {
            ForEach(profile.blueArts) { candidate in
                blueArtCard(candidate)
            }
        }
    }

    @ViewBuilder private func blueArtCard(_ candidate: BlueArtLearning.Candidate) -> some View {
        if let art = candidate.forms.first {
            let learned = candidate.forms.contains { $0.isLearned(in: progress) }
            let equipped = art.isEquipped(in: progress)
            let ready = candidate.forms.contains { form in
                form.weaponArt && form.isEquipped(in: progress)
                    && form.conditions(guide: guide, progress: progress).allSatisfy { $0.gap == 0 }
            }
            let status = if learned { "已习得" }
                else if ready { "条件已达标" }
                else if art.weaponArt { equipped ? "学习中" : "待装备" }
                else { art.scripted ? "待剧情解锁" : "未习得" }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(art.name).font(CodexType.title)
                    Spacer(minLength: 6)
                    CodexBadge(title: status, tone: learned ? .teal : ready ? .blue : .plain)
                }
                if let leader = art.leader {
                    Label(leader, systemImage: "person.badge.shield.checkmark")
                        .font(CodexType.small.weight(.semibold))
                }
                if !art.trigger.isEmpty {
                    Text(art.trigger).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
                if art.weaponArt {
                    blueArtWeaponRequirements(candidate.forms)
                } else {
                    if !art.equipment.isEmpty { blueArtEquipment(art) }
                    if !art.note.isEmpty {
                        Text(art.note).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    }
                }
            }
            .wikiDetailCard()
        }
    }

    @ViewBuilder private func blueArtWeaponRequirements(_ forms: [BlueArtLearning]) -> some View {
        let grouped = Dictionary(grouping: forms, by: \.requirements)
        var seen = Set<BlueArtLearning.Requirements>()
        let order = forms.map(\.requirements).filter { seen.insert($0).inserted }
        ForEach(order, id: \.self) { requirement in
            if let group = grouped[requirement], let preferred = group.first {
                blueArtEquipment(preferred)
                ForEach(preferred.conditions(guide: guide, progress: progress)) { condition in
                    SkillRequirementMeter(condition: condition)
                }
                if group.count > 1 {
                    DisclosureGroup("其他装备形态 · \(group.dropFirst().map(\.equipment).joined(separator: "、"))") {
                        ForEach(group.dropFirst()) { form in
                            blueArtEquipment(form).padding(.top, 6)
                        }
                    }
                    .font(CodexType.small)
                }
            }
        }
    }

    private func blueArtEquipment(_ form: BlueArtLearning) -> some View {
        let growthPaths = form.item.map { item in
            guide.equipmentPaths(for: progress.battlePC).compactMap { path -> [BlueArtLearning.EquipmentStep]? in
                guard let end = path.firstIndex(of: item) else { return nil }
                return path[...end].compactMap { step in
                    guide.equipmentNames[Int(step)].map { .init(id: step, name: $0) }
                }
            }
        } ?? []
        let usesGrowthPath = progress.battlePC != 0 && !growthPaths.isEmpty
        let paths = usesGrowthPath ? growthPaths : form.routes
        let equippedPaths = paths.compactMap { path -> [BlueArtLearning.EquipmentStep]? in
            guard let current = path.dropLast().lastIndex(where: { progress.equippedArtItems.contains($0.id) }) else {
                return nil
            }
            return Array(path[current...])
        }
        let route = (equippedPaths.isEmpty ? paths : equippedPaths).min { $0.count < $1.count }
        let routeLabel = usesGrowthPath ? "队友成长路线" : "工坊派生路线"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let item = form.item {
                    NavigationLink(value: Route(id: "item:\(item)")) {
                        ReferenceItemTitle(title: form.equipment, id: "item:\(item)", fallback: Palette.blue)
                            .font(CodexType.small.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                }
                if form.isEquipped(in: progress) {
                    CodexBadge(title: "已装备", tone: .teal)
                }
            }
            if let route, route.count > 1 {
                Text(routeLabel + " · " + route.map(\.name).joined(separator: " → "))
                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(routeLabel + " " + route.map(\.name).joined(separator: "、"))
            }
        }
    }

    private var nextSkill: some View {
        let routes = profile.routes
        let active = route.flatMap { routes.contains($0) ? $0 : nil }
            ?? (routes.contains(21) ? 21 : routes.first)
        let options = active.flatMap { profile.candidates[$0] } ?? []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("下一招").font(CodexType.title)
                Spacer()
                if let active {
                    WikiDropdown(title: "学习路线") {
                        WikiDropdownLabel(value: category(active))
                    } rows: { select in
                        ForEach([SectionTab.weapon, .magic, .item], id: \.self) { type in
                            let ids = routes.filter(type.includes)
                            if !ids.isEmpty {
                                Text(type.rawValue).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                ForEach(ids, id: \.self) { id in
                                    WikiDropdownRow(title: category(id), selected: active == id) {
                                        select { route = id }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if let candidate = options.first {
                candidateRow(candidate)
                if !candidate.missing.isEmpty {
                    let def = candidate.definition
                    if def.category < 8 {
                        Text("练习建议 · 用\(category(def.category))发动武技" +
                             (def.weapon > 0 ? "，使用\(category(def.weapon))类武器。" : "。"))
                    } else if let learned = profile.learned[def.category]?.first {
                        Text("练习建议 · 使用已学的「\(learned.name)」积累\(category(def.category))经验。")
                    }
                }
                if !candidate.definition.note.isEmpty { Text(candidate.definition.note).foregroundStyle(Palette.secondaryInk) }
                if options.count > 1 {
                    DisclosureGroup("同路线其他候选（\(options.count - 1)）") {
                        ForEach(options.dropFirst()) { other in
                            Divider()
                            candidateRow(other)
                        }
                    }
                }
                Text("按已开启路线的经验门槛推算，实际习得以游戏结算为准。")
                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            } else {
                Text(active == 20 ? "禁咒需要组合施放，无法单凭经验推算下一招。" : "此路线当前没有可推算的新招。").foregroundStyle(Palette.secondaryInk)
            }
        }
        .font(CodexType.body)
        .wikiDetailCard()
    }

    private func candidateRow(_ candidate: SkillLearningGuide.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(candidate.definition.name).font(CodexType.body.weight(.semibold))
            ForEach(candidate.conditions) { req in
                SkillRequirementMeter(condition: req)
            }
            if let hint = candidate.equipmentHint { Text(hint).foregroundStyle(Palette.gold) }
            if candidate.missing.isEmpty { Text("经验已达标，存档尚未习得。").foregroundStyle(Palette.secondaryInk) }
        }
    }

    private var categoryExperience: some View {
        let keys = progress.categories.keys.sorted().filter { $0 < 14 }
        return VStack(alignment: .leading, spacing: 8) {
            Text("持法与武器熟练度").font(CodexType.title)
            ForEach(keys, id: \.self) { id in
                if let value = progress.categories[id] {
                    Divider()
                    HStack {
                        Text("\(category(id)) · Lv.\(value.level)").font(CodexType.body)
                        if id == progress.equippedStyle {
                            Text("当前持法").font(CodexType.label).foregroundStyle(Palette.teal)
                        }
                    }
                    SkillXPMeter(xp: value.xp, target: value.level < 32 ? guide.target(id, level: value.level + 1) : nil)
                }
            }
            if keys.isEmpty { Text("尚无熟练度记录").foregroundStyle(Palette.secondaryInk) }
        }
        .wikiDetailCard()
    }

    private func schoolCard(_ id: Int) -> some View {
        let known = profile.learned[id] ?? []
        let options = profile.candidates[id] ?? []
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(category(id)).font(CodexType.title)
                Spacer()
                if let value = progress.categories[id] { Text("Lv.\(value.level)").font(CodexType.small) }
            }
            if let value = progress.categories[id] {
                SkillXPMeter(xp: value.xp, target: value.level < 32 ? guide.target(id, level: value.level + 1) : nil)
            }
            if let next = options.first {
                Divider()
                Text("下一招").font(CodexType.small).foregroundStyle(Palette.gold)
                candidateRow(next)
                if options.count > 1 {
                    DisclosureGroup("其他候选（\(options.count - 1)）") {
                        ForEach(options.dropFirst()) { candidate in
                            Divider()
                            candidateRow(candidate)
                        }
                    }
                }
            } else if id == 20 {
                Text("禁咒需要组合施放。").font(CodexType.label)
            }
            ForEach(known) { def in
                Divider()
                learnedRow(def, showCategory: false)
            }
            if known.isEmpty { Text("尚未习得招式").foregroundStyle(Palette.secondaryInk) }
        }
        .wikiDetailCard()
    }

    @ViewBuilder private func learnedRow(_ definition: SkillLearningGuide.Definition, showCategory: Bool) -> some View {
        if let art = progress.arts[definition.id] {
            let value = art.experience
            Text(definition.form(level: value.level, stage: art.stage)?.name ?? "\(definition.name) \(ranks[value.level])")
                .font(CodexType.body.weight(.semibold))
            if showCategory { Text(category(definition.category)).font(CodexType.label).foregroundStyle(Palette.secondaryInk) }
            SkillXPMeter(xp: value.xp, target: value.level < 5 ? definition.curve[value.level] : nil)
            if !definition.note.isEmpty {
                Text(definition.note).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
        }
    }

    private var acquired: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("最接近升级").font(CodexType.title)
            ForEach(profile.closest) { definition in
                Divider()
                learnedRow(definition, showCategory: true)
            }
            if profile.closest.isEmpty { Text("没有可升级的已学技能").foregroundStyle(Palette.secondaryInk) }
        }
        .wikiDetailCard()
    }
}

private struct WeaponStyleCard: View {
    let card: SkillLearningGuide.StyleCard
    let guide: SkillLearningGuide
    let progress: SkillProgress
    @State private var expanded: Set<Int> = []
    @Environment(\.dynamicTypeSize) private var textSize

    private let stages = ["神速", "光速", "基础", "无双", "神威"]
    private let ranks = ["", "Ⅰ", "Ⅱ", "Ⅲ", "Ⅳ", "Ⅴ"]

    private func category(_ id: Int) -> String { SkillLearningGuide.names[id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(category(card.id)).font(CodexType.title)
                if card.id == progress.equippedStyle {
                    Text("当前持法").font(CodexType.label).foregroundStyle(Palette.teal)
                }
                Spacer(minLength: 0)
                if !card.known.isEmpty {
                    let ids = Set(card.known.map(\.id))
                    let allOpen = ids.isSubset(of: expanded)
                    Button(allOpen ? "全部收起" : "全部展开") {
                        expanded = allOpen ? [] : ids
                    }
                    .font(CodexType.small)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("style-toggle-\(card.id)")
                }
            }
            if let next = card.next { nextSkill(next) }
            ForEach(card.known) { def in
                if let art = progress.arts[def.id] {
                    Divider()
                    skillRow(def, art)
                    if expanded.contains(def.id) {
                        derivation(def, art)
                    }
                }
            }
            if card.known.isEmpty { Text("尚未习得招式").foregroundStyle(Palette.secondaryInk) }
        }
        .font(CodexType.body)
        .wikiDetailCard()
    }

    private func nextSkill(_ next: SkillLearningGuide.Candidate) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("下一招 · " + next.definition.name).font(CodexType.body.weight(.semibold))
                .foregroundStyle(Palette.gold)
            ForEach(next.conditions) { req in
                SkillRequirementMeter(condition: req)
            }
            if let hint = next.equipmentHint { Text(hint) }
            if next.missing.isEmpty { Text("经验已达标，存档尚未习得。") }
        }
        .font(CodexType.small)
        .foregroundStyle(Palette.secondaryInk)
        .padding(.bottom, 4)
    }

    private func skillRow(_ def: SkillLearningGuide.Definition, _ art: SkillProgress.Art) -> some View {
        let level = art.experience.level
        let nativeName = def.form(level: level, stage: art.stage)?.name ?? def.name
        let suffix = ["", "", " II", " III", " IV", " V"][level]
        let name = level > 1 && nativeName.hasSuffix(suffix) ? String(nativeName.dropLast(suffix.count)) : nativeName
        let open = expanded.contains(def.id)
        let title = Text("\(Text(name).font(CodexType.body.weight(.semibold)))  \(Text(ranks[level]).font(CodexType.small))")
        let indicator = Image(systemName: open ? "chevron.up" : "chevron.down")
            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        let xp = art.experience.xp
        return Button {
            if open { expanded.remove(def.id) } else { expanded.insert(def.id) }
        } label: {
            ViewThatFits(in: .horizontal) {
                if !textSize.isAccessibilitySize {
                    HStack(spacing: 10) {
                        title.fixedSize()
                        Spacer(minLength: 6)
                        experienceBar(xp, def, level)
                        indicator
                    }
                    .frame(minWidth: 320)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        title.fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        indicator
                    }
                    experienceBar(xp, def, level)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(open ? "派生已展开" : "派生已收起")
        .accessibilityIdentifier("weapon-skill-\(def.id)")
    }

    private func experienceBar(_ xp: Int, _ def: SkillLearningGuide.Definition, _ level: Int) -> some View {
        HStack(spacing: 6) {
            let target = level < 5 ? def.curve[level] : nil
            ProgressView(value: target.map { min(1, Double(xp) / Double(max(1, $0))) } ?? 1)
                .frame(minWidth: 72, idealWidth: 90, maxWidth: 140)
                .tint(target == nil ? Palette.teal : Palette.blue)
                .accessibilityHidden(true)
            Text(target.map { "\(xp) / \($0)" } ?? "MAX").foregroundStyle(Palette.secondaryInk)
        }
        .font(CodexType.label).monospacedDigit().fixedSize(horizontal: true, vertical: false)
    }

    private func derivation(_ def: SkillLearningGuide.Definition, _ art: SkillProgress.Art) -> some View {
        let step = art.directionXP.signum()
        return VStack(alignment: .leading, spacing: 6) {
            DirectionMeter(art: art, guide: guide)
            if step != 0 {
                ViewThatFits(in: .horizontal) {
                    HStack { stageLabels(def, art, step: step) }
                    VStack(alignment: .leading) { stageLabels(def, art, step: step) }
                }
                Divider()
                let direction = step < 0 ? "速度" : "力量"
                if let next = def.form(level: art.experience.level, stage: art.stage + step),
                   let gap = guide.directionGap(art, step: step) {
                    Text("\(direction)方向 · \(next.name)")
                    if let hint = guide.equipmentHint(weapon: next.weapon, progress: progress) {
                        Text(hint).font(CodexType.label).foregroundStyle(Palette.gold)
                    }
                    Text(gap > 0 ? "还差 \(gap) 派生经验" : "派生经验已达标")
                        .font(CodexType.small.weight(.semibold))
                    SkillRequirementMeter(condition: guide.condition(category: def.category, level: next.required, progress: progress))
                    if next.weapon > 0 {
                        SkillRequirementMeter(condition: guide.condition(category: next.weapon, level: next.weaponLevel, progress: progress))
                    }
                } else {
                    Text("\(direction)方向 · 已到尽头").foregroundStyle(Palette.secondaryInk)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(Palette.sidebar, in: .rect(cornerRadius: 8))
    }

    @ViewBuilder private func stageLabels(_ def: SkillLearningGuide.Definition, _ art: SkillProgress.Art, step: Int) -> some View {
        ForEach(stages.indices, id: \.self) { i in
            if (i - 2) * step >= 0, def.form(level: art.experience.level, stage: i - 2) != nil {
                let current = i == art.stage + 2
                let learned = art.learned & (1 << i) != 0
                VStack {
                    Text(stages[i]).font(CodexType.body.weight(.semibold))
                    Text(current ? "当前" : learned ? "✓ 已学" : "未学").font(CodexType.label)
                }
                .fixedSize()
                .padding(5)
                .foregroundStyle(current ? Palette.blue : learned ? Palette.teal : Palette.secondaryInk)
                .background(Palette.sidebar, in: .rect(cornerRadius: 6))
            }
        }
    }
}

private struct SkillRequirementMeter: View {
    let condition: SkillLearningGuide.Condition

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(SkillLearningGuide.names[condition.id]) Lv.\(condition.level)")
                .font(CodexType.small)
            SkillXPMeter(xp: condition.xp, target: condition.target, fulfilled: condition.currentLevel >= condition.level)
        }
    }
}

private struct SkillXPMeter: View {
    let xp: Int
    let target: Int?
    var fulfilled = false

    var body: some View {
        let remaining = fulfilled ? 0 : max(0, (target ?? xp) - xp)
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                if let target, target > 0 { Text("\(xp) / \(target)") }
                else { Text("\(xp) 经验") }
                Spacer(minLength: 4)
                if target == nil { Text("MAX") }
                else if remaining == 0 { Label("已达标", systemImage: "checkmark") }
                else { Text("还差 \(remaining) 经验") }
            }
            .font(CodexType.label).monospacedDigit()
            ProgressView(value: remaining == 0 ? 1 : Double(xp) / Double(max(1, target ?? 1)))
                .tint(remaining == 0 ? Palette.teal : Palette.blue)
                .accessibilityHidden(true)
        }
        .foregroundStyle(Palette.secondaryInk)
        .accessibilityElement(children: .combine)
    }
}

// Both directions share a signed counter. Zero anchors the fill and the
// two small ticks mark the next reachable thresholds for the current form.
private struct DirectionMeter: View {
    let art: SkillProgress.Art
    let guide: SkillLearningGuide

    private func signed(_ value: Int) -> String { value > 0 ? "+\(value)" : String(value) }

    var body: some View {
        let xp = max(-guide.high, min(guide.high, art.directionXP))
        let goals = [-1, 1].compactMap { guide.directionTarget(art, step: $0) }
        VStack(alignment: .leading, spacing: 4) {
            Text("派生经验 \(signed(xp))").font(CodexType.small.weight(.semibold))
            GeometryReader { proxy in
                let travel = max(0, proxy.size.width - 10)
                let center = proxy.size.width / 2
                let scale = travel / (2 * CGFloat(max(1, guide.high)))
                let offset = CGFloat(xp) * scale
                ZStack {
                    Capsule().fill(Palette.outline.opacity(0.5)).frame(height: 5)
                    Capsule().fill(xp < 0 ? Palette.blue : Palette.gold)
                        .frame(width: abs(offset), height: 5).offset(x: offset / 2)
                    ForEach(goals, id: \.self) { goal in
                        Rectangle().fill(Palette.secondaryInk).frame(width: 1.5, height: 10)
                            .position(x: center + CGFloat(goal) * scale, y: 7)
                    }
                    Rectangle().fill(Palette.secondaryInk).frame(width: 1, height: 9)
                    Circle().fill(Palette.ink).frame(width: 8, height: 8).offset(x: offset)
                }
                .frame(width: proxy.size.width, height: 14)
            }
            .frame(height: 14).accessibilityHidden(true)
            ZStack {
                HStack {
                    Text("速度 −\(guide.high)")
                    Spacer()
                    Text("力量 +\(guide.high)")
                }
                Text("0")
            }
            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}
