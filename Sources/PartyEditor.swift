import SwiftUI

private struct PartyPreset: Codable, Identifiable {
    var id = UUID()
    var name: String
    let squads: [PartySquad]
    let characters: [Int: Int]
    let roles: [PartyRole]
    let locks: Set<Int>
}

struct PartyEditor<Controls: View>: View {
    let save: TeammateSave
    let remote: Bool
    var localBookmark = Data()
    var onSaved: () -> Void = {}
    @ViewBuilder let controls: () -> Controls
    @State private var original: TeammateSave?
    @State private var draft: [PartySquad] = []
    @State private var profiles: [Int: PartyMemberProfile] = [:]
    @State private var team = 0
    @State private var compactDetail = false
    private struct SealPlan {
        let before, after: [PartySquad]
        let fingerprint: Data
        let summary: String
    }
    @State private var sealPlan: SealPlan?
    @State private var sealName = ""
    @State private var confirmingDisband = false
    @State private var formationPreviewID: Int?
    @State private var formationFocus: PartyRules.Focus?
    @State private var recommendedFormationID: Int?
    @State private var fitTargetID: Int?
    @State private var replacementTrait: Int?
    @State private var position: Int?
    @State private var search = ""
    @State private var filter = "全部"
    @State private var roles = Array(repeating: PartyRole.balanced, count: 5)
    @State private var locks: Set<Int> = []
    @State private var undo: [[PartySquad]] = []
    @State private var redo: [[PartySquad]] = []
    @State private var cross = false
    @State private var arcana: ArcanaParty = .blackHole
    @State private var arcanaLeader = -1
    @State private var proposalSummary: String?
    @State private var busy = false
    @State private var proposal: [PartySquad]?
    @State private var notice = ""
    @State private var presetName = ""
    @State private var naming = false
    @State private var renaming: UUID?
    @State private var deleting: PartyPreset?
    @State private var overwrite: PartyPreset?
    @State private var restoring: PartyPreset?
    @State private var restoreWarnings: [String] = []
    @State private var previewTeams: Set<Int> = []
    @State private var retryWrite = false
    @AppStorage("party.editor.presets.v1") private var presetsData = Data()
    @AppStorage("wiki.lanSavePairingCode") private var pairingCode = ""
    @AppStorage("wiki.lanSaveHost") private var host = ""
    @State private var writeSummary = ""
    @State private var currentRequest: PartyWriteRequest?
    @State private var promptWrite = false

    private var model: TeammateSave { original ?? save }
    private var members: [TeammateSave.Teammate] { model.skillSquads.flatMap { $0 } + model.skillReserves }
    private var membersByID: [Int: TeammateSave.Teammate] { Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) }) }
    private var owned: Set<UInt32> { Set(model.progress.inventory?.keys.map { $0 } ?? []) }
    private var presets: [PartyPreset] { (try? JSONDecoder().decode([PartyPreset].self, from: presetsData)) ?? [] }
    private var changedSource: Bool { original?.fingerprint != save.fingerprint }

    var body: some View {
        Group {
            if draft.count == 5 {
                WorkspaceLayout { proxy, regular in
                    let fold = proxy.wikiActiveFoldFrame
                    if let f = fold, !f.isNull, f.height > f.width, f.minX > 0, f.maxX < proxy.size.width {
                        HStack(spacing: 0) { sidebar.frame(width: f.minX); Spacer().frame(width: f.width); detail }
                    } else if let f = fold, !f.isNull, f.minY > 0, f.maxY < proxy.size.height, f.width > f.height {
                        VStack(spacing: 0) { detail.frame(height: f.minY); Spacer().frame(height: f.height); sidebar }
                    } else if regular && proxy.size.width >= 550 {
                        HStack(spacing: 0) { sidebar.frame(width: proxy.size.width * 0.36); Divider(); detail }
                    } else if compactDetail {
                        detail.wikiOuterDetailNavigation(team, in: Array(0..<5), select: { team = $0 })
                    } else { sidebar }
                }
            } else { ProgressView("读取编队") }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                presetMenu
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("全队切换魔封之阵", systemImage: "shield.lefthalf.filled", action: prepareSeal)
                    .disabled(draft.count != 5 || busy || changedSource)
            }
        }
        .onChange(of: draft) { _, _ in retryWrite = false; formationPreviewID = nil }
        .onChange(of: proposal == nil) { _, dismissed in
            if dismissed { proposalSummary = nil }
        }
        .onChange(of: team) { _, _ in
            formationPreviewID = nil
            formationFocus = nil
            fitTargetID = nil
        }
        .onChange(of: formationPreviewID) { _, id in
            if id != recommendedFormationID { recommendedFormationID = nil }
        }
        .onChange(of: roles[team]) { _, _ in recommendedFormationID = nil }
        .onChange(of: formationFocus) { _, _ in recommendedFormationID = nil }
        .task(id: save.fingerprint) {
            if original == nil || draft == original?.party ||
                (save.id == original?.id && draft.count == 5 && zip(draft, save.party).allSatisfy { requested, actual in
                    requested.slots == actual.slots &&
                    (requested.slots.allSatisfy { $0 == nil } || requested.formation == actual.formation)
                }) {
                await load(save)
            }
        }
        .sheet(isPresented: Binding(get: { position != nil }, set: { if !$0 { position = nil } })) {
            if let p = position { picker(p) }
        }
        .sheet(isPresented: Binding(get: { proposal != nil }, set: { if !$0 { proposal = nil } })) {
            if let proposal { preview(proposal) }
        }
        .alert("切换魔封之阵前，保存当前全队预设？", isPresented: Binding(
            get: { sealPlan != nil }, set: { if !$0 { sealPlan = nil } }
        ), presenting: sealPlan) { plan in
            TextField("预设名称", text: $sealName)
            Button("保存并切换") { applySeal(plan, savePreset: true) }
            Button("不保存，直接切换") { applySeal(plan, savePreset: false) }
            Button("取消", role: .cancel) {}
        } message: { plan in
            Text(plan.summary)
        }
        .alert(renaming == nil ? "命名保存" : "重命名方案", isPresented: $naming) {
            TextField("方案名称", text: $presetName)
            Button("保存") { storePreset() }
            Button("取消", role: .cancel) {}
        }
        .alert("删除「" + (deleting?.name ?? "") + "」？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("删除", role: .destructive) { if let id = deleting?.id { persist(presets.filter { $0.id != id }) } }
            Button("取消", role: .cancel) {}
        }
        .alert("用当前编队更新同名方案？", isPresented: Binding(get: { overwrite != nil }, set: { if !$0 { overwrite = nil } })) {
            Button("更新方案") {
                if let item = overwrite {
                    var replacement = makePreset(item.name); replacement.id = item.id
                    persist(presets.map { $0.id == item.id ? replacement : $0 })
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("解散\(TeammateSave.squadTitles[team])？", isPresented: $confirmingDisband) {
            Button("解散小队", role: .destructive) { disband(confirmed: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这队的所有成员都会回到板凳。你可以用「撤销」恢复。")
        }
        .alert("保存到原存档", isPresented: $promptWrite) {
            Button(remote ? "覆盖原存档" : "已退出游戏，覆盖原存档") { Task { await sendWrite() } }
            Button("取消", role: .cancel) {}
        } message: { Text(remote ? writeSummary : "请先保存并彻底退出 iPhone 上的游戏。\n\n" + writeSummary) }
        .alert("队伍编辑", isPresented: Binding(get: { !notice.isEmpty }, set: { if !$0 { notice = "" } })) {
            Button("好") {}
        } message: { Text(notice) }
    }

    private var presetMenu: some View {
        WikiDropdown(title: "编队预设") {
            Label("编队预设", systemImage: "rectangle.on.rectangle")
        } rows: { select in
            WikiDropdownRow(title: "保存为预设", icon: "plus") {
                select { renaming = nil; presetName = ""; naming = true }
            }
            ForEach(presets) { preset in
                DisclosureGroup(preset.name) {
                    WikiDropdownRow(title: "套用预设", icon: "checkmark") { select { applyPreset(preset) } }
                    WikiDropdownRow(title: "重命名", icon: "pencil") {
                        select { renaming = preset.id; presetName = preset.name; naming = true }
                    }
                    WikiDropdownRow(title: "更新为当前编队", icon: "arrow.clockwise") { select { overwrite = preset } }
                    WikiDropdownRow(title: "删除", icon: "trash", destructive: true) { select { deleting = preset } }
                }
                .font(CodexType.body)
                .padding(8)
                .wikiSidebarCard()
            }
        }
        .disabled(draft.count != 5)
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 5) {
                controls()
                Text("出战 \(draft.flatMap(\.slots).compactMap { $0 }.count)/\(model.partyUnitLimit) 人 · 开放 \(model.partySquadLimit) 队")
                    .font(.caption).foregroundStyle(.secondary)
                if changedSource {
                    Text("当前草稿基于" + model.label).font(.caption)
                    Button("将草稿套用到所选存档") {
                        let saved = makePreset("草稿")
                        Task { await load(save); applyPreset(saved) }
                    }
                }
                ForEach(draft.indices, id: \.self) { i in
                    Button {
                        team = i; compactDetail = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text(TeammateSave.squadTitles[i]); Spacer(); Text("\(draft[i].slots.compactMap { $0 }.count)/5") }
                            Text(draft[i].slots.allSatisfy { $0 == nil } ? "空队" : PartyRules.game?.tier(draft[i].formation)?.name ?? "未选阵型")
                                .font(.caption)
                            HStack(spacing: 3) {
                                ForEach(draft[i].slots.compactMap { $0 }, id: \.self) { id in
                                    if let m = membersByID[id] { portrait(m, 27) }
                                }
                            }
                        }.wikiSidebarRow(selected: i == team)
                    }.buttonStyle(.plain)
                }
                Text("板凳队员").font(.headline).padding(.top, 8)
                let active = Set(draft.flatMap(\.slots).compactMap { $0 })
                ForEach(members.filter { !active.contains($0.id) }) { m in
                    HStack { portrait(m, 30); Text(m.name) }.wikiSidebarRow()
                }
            }.padding(8)
        }.background(Palette.sidebar)
    }

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Button("队伍列表") { compactDetail = false; formationPreviewID = nil }
                    Spacer()
                    Button("撤销", systemImage: "arrow.uturn.backward") {
                        if let previous = undo.popLast() { redo.append(draft); draft = previous }
                    }.disabled(undo.isEmpty)
                    Button("重做", systemImage: "arrow.uturn.forward") {
                        if let next = redo.popLast() { undo.append(draft); draft = next }
                    }.disabled(redo.isEmpty)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("编队推荐").font(.headline)
                    WikiChoiceDropdown(title: "小队用途", selection: $roles[team],
                                       options: PartyRole.allCases, showsTitle: true, name: \.rawValue)
                    Toggle("单队推荐时允许跨队调人", isOn: $cross)
                    HStack {
                        Button("推荐本队") { recommend([team]) }
                        Spacer()
                        Button("推荐全队") { recommend(Array(0..<5)) }
                    }.disabled(busy || profiles.isEmpty)
                    if busy { ProgressView() }
                }.wikiDetailCard()
                arcanaCard
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text(TeammateSave.squadTitles[team]).font(.title2.bold()); Spacer()
                        Button(lockedTeam ? "解锁整队" : "固定整队") {
                            let wasLocked = lockedTeam
                            for p in 0..<5 { let k = team*5+p; if !wasLocked { locks.insert(k) } else { locks.remove(k) } }
                        }
                    }
                    if draft[team].slots.contains(where: { $0 != nil }) {
                        Button("解散小队", systemImage: "person.3.sequence") { disband(confirmed: false) }
                            .foregroundStyle(Palette.red)
                            .disabled(busy)
                    }
                    formationPicker
                    if formationPreviewID != nil, let tier = displayedFormation {
                        previewBoard(tier)
                    } else {
                        board
                    }
                    if let id = formationPreviewID {
                        HStack {
                            Button("取消预览") { formationPreviewID = nil }
                            Spacer()
                            Button("应用阵型") {
                                var next = draft
                                next[team].formation = id
                                commit(next)
                                formationPreviewID = nil
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(id == draft[team].formation)
                        }
                    }
                    ForEach(0..<5, id: \.self) { p in
                        let m = draft[team].slots[p].flatMap { membersByID[$0] }
                        HStack {
                            Button { choose(p) } label: {
                                HStack { if let m { portrait(m, 31) }
                                    VStack(alignment: .leading) {
                                        Text("\(p == 0 ? "队长" : "\(p+1) 号位") · \(m?.name ?? "空位")")
                                        if formationPreviewID == nil, let rates = displayedFormation?.rates[p] {
                                            Text(Self.effects(rates)).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Button { toggle(team*5+p) } label: { Image(systemName: locks.contains(team*5+p) ? "lock.fill" : "lock.open") }
                                .accessibilityLabel("固定或释放站位")
                        }
                        if p < 4 { Divider() }
                    }
                    if draft[team].slots.contains(where: { $0 != nil }),
                       !draft[team].slots.compactMap({ $0 }).contains(where: { (profiles[$0]?.revives ?? 0) > 0 }) {
                        Label("本队无人习得复活招式", systemImage: "cross.case").font(.caption)
                    }
                }.wikiDetailCard()
                formationFitCard
                VStack(alignment: .leading, spacing: 12) {
                    Button("恢复读档时的阵容") { commit(model.party) }.disabled(draft == model.party)
                    if remote || LocalPartySave.canRefresh {
                        Button("保存到原存档") { Task { await prepareWrite() } }
                            .disabled((!remote && localBookmark.isEmpty) || busy || changedSource || draft == model.party)
                    } else {
                        Text("本机未启用编队回写，可从工具栏保存预设。").font(.caption).foregroundStyle(.secondary)
                    }
                    if retryWrite { Button("重试保存") { Task { await sendWrite() } }.disabled(busy) }
                }.wikiDetailCard()
            }.padding(16)
        }.background(Palette.paper)
    }

    private var arcanaCard: some View {
        let eligible = members.filter { model.partyLeaders.contains($0.id) }
        return VStack(alignment: .leading, spacing: 10) {
            Text("禁咒编队").font(.headline)
            WikiChoiceDropdown(title: "目标禁咒", selection: $arcana,
                               options: ArcanaParty.allCases, showsTitle: true, name: \.title)
            if let reference = arcana.reference {
                Text(reference.leader + "\n" + reference.members)
                    .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            }
            WikiChoiceDropdown(title: "指定队长", selection: $arcanaLeader,
                               options: [-1] + eligible.map(\.id), showsTitle: true) { id in
                guard let member = membersByID[id] else { return "选择队长" }
                return member.name + (arcana.canLead(member.skills) ? "" : " · 起手法术未达标")
            }
            Button("自动分配队员", systemImage: "sparkles") { recommendArcana() }
                .disabled(arcanaLeader < 0 || busy || changedSource || team >= model.partySquadLimit
                          || model.partyForcedSquads.contains(team))
            Text(cross ? "可从其他小队调入未固定的队员，保留其队长。" : "从本队和板凳分配。可在上方开启跨队调人。")
                .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
        }.wikiDetailCard()
    }

    private var lockedTeam: Bool { (0..<5).allSatisfy { locks.contains(team*5+$0) } }
    private func toggle(_ key: Int) { if !locks.insert(key).inserted { locks.remove(key) } }
    private func choose(_ p: Int, trait: Int? = nil) {
        search = ""; filter = "全部"; replacementTrait = trait; position = p
    }
    private func portrait(_ m: TeammateSave.Teammate, _ size: CGFloat) -> some View {
        CharacterPortrait(entryID: CharacterPortrait.guideID(named: m.name), size: size, teammateID: m.characterID)
    }

    private var displayedFormation: PartyRules.Tier? {
        PartyRules.game?.tier(formationPreviewID ?? draft[team].formation)
    }

    private var formationPicker: some View {
        let families = Set(PartyRules.game?.tiers.filter { owned.contains($0.scroll) }.map(\.family) ?? [])
        let available = families.sorted().compactMap { effective($0, draft[team]) }
        let byFocus = Dictionary(grouping: available.flatMap { tier in
            PartyRules.Focus.matching(tier.rates).map { (focus: $0, tier: tier) }
        }, by: \.focus).mapValues { $0.map(\.tier) }
        let options = formationFocus.map { byFocus[$0] ?? [] } ?? available
        let editable = !model.partyForcedSquads.contains(team)
        let index = options.firstIndex { $0.id == displayedFormation?.id }
        return VStack(alignment: .leading, spacing: 6) {
            if editable, !available.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        formationChip("全部", selected: formationFocus == nil) { formationFocus = nil }
                        ForEach(PartyRules.Focus.allCases, id: \.self) { focus in
                            let matches = byFocus[focus] ?? []
                            formationChip(focus.rawValue, selected: formationFocus == focus) {
                                formationFocus = focus
                                if !matches.contains(where: { $0.id == displayedFormation?.id }) {
                                    formationPreviewID = matches.first?.id
                                }
                            }
                            .disabled(matches.isEmpty)
                            .opacity(matches.isEmpty ? 0.5 : 1)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            HStack {
                WikiDropdown(title: "选择阵型") {
                    WikiDropdownLabel(value: displayedFormation?.name ?? "选择阵型", icon: "square.grid.3x3")
                } rows: { select in
                    ForEach(options) { tier in
                        WikiDropdownRow(title: tier.name, selected: tier.id == displayedFormation?.id) {
                            select { formationPreviewID = tier.id }
                        }
                    }
                }
                .accessibilityLabel("选择阵型")
                .accessibilityValue(displayedFormation?.name ?? "")
                .disabled(options.isEmpty || !editable)
                Spacer()
                if options.count > 1, editable {
                    Group {
                        Button("上一阵型", systemImage: "chevron.left") {
                            formationPreviewID = options[((index ?? 0) + options.count - 1) % options.count].id
                        }
                        Button("下一阵型", systemImage: "chevron.right") {
                            formationPreviewID = options[((index ?? -1) + 1) % options.count].id
                        }
                    }.labelStyle(.iconOnly).buttonStyle(.bordered)
                }
            }
            if editable {
                HStack {
                    Button("推荐阵型", systemImage: "sparkles") {
                        guard let tier = PartyRecommendation.formation(
                            for: draft[team], role: roles[team], options: options, profiles: profiles
                        ) else { return }
                        recommendedFormationID = tier.id
                        formationPreviewID = tier.id
                    }
                    .buttonStyle(.bordered)
                    .disabled(options.isEmpty || !draft[team].slots.contains { id in
                        id.flatMap { profiles[$0] } != nil
                    })
                    if let id = recommendedFormationID, id == formationPreviewID {
                        Text(id == draft[team].formation ? "当前阵型已是首选" : "适合「\(roles[team].rawValue)」")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if formationPreviewID != nil {
                Text("预览 · 当前阵型：\(PartyRules.game?.tier(draft[team].formation)?.name ?? "未设置")")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var formationFitCard: some View {
        if let rules = PartyRules.game {
            let inventory = owned
            let options = Dictionary(grouping: rules.tiers, by: \.scroll).values
                .compactMap { $0.max { $0.level < $1.level } }
                .sorted { (inventory.contains($0.scroll) ? 0 : 1, $0.family, $0.level, $0.id)
                    < (inventory.contains($1.scroll) ? 0 : 1, $1.family, $1.level, $1.id) }
            let selected = options.first { $0.id == fitTargetID }
                ?? options.first { $0.scroll == displayedFormation?.scroll }
            let squad = draft[team]
            let roster = membersByID
            let characters = squad.slots.compactMap { $0.flatMap { roster[$0]?.characterID } }
            let canEdit = !busy && !changedSource && team < model.partySquadLimit
                && !model.partyForcedSquads.contains(team)
            VStack(alignment: .leading, spacing: 8) {
                Text("阵型适配").font(.headline)
                WikiDropdown(title: "目标阵型") {
                    WikiDropdownLabel(value: selected?.name ?? "选择目标阵型", icon: "square.grid.3x3")
                } rows: { select in
                    ForEach(options) { tier in
                        WikiDropdownRow(title: tier.name, icon: inventory.contains(tier.scroll) ? nil : "lock.fill",
                                        selected: selected?.id == tier.id) {
                            select { fitTargetID = tier.id }
                        }
                    }
                }
                if let target = selected {
                    if !inventory.contains(target.scroll) {
                        Label("尚未取得该阵型", systemImage: "lock.fill").font(CodexType.label)
                    }
                    if characters.count == squad.slots.compactMap({ $0 }).count,
                       let totals = rules.totals(for: characters) {
                        let required = target.needs.indices.filter { target.needs[$0] > 0 }
                        if required.isEmpty { Text("该阵型没有队员类型限制").font(CodexType.label) }
                        ForEach(required, id: \.self) { trait in
                            fitRequirement(trait, count: totals[trait], needed: target.needs[trait],
                                           squad: squad, roster: roster, canEdit: canEdit)
                        }
                    } else {
                        Text("当前小队有队员类型资料缺失").font(CodexType.label)
                    }
                    Button("自动适配", systemImage: "person.2.badge.gearshape") {
                        fitFormation(target, rules: rules)
                    }.disabled(!canEdit || !inventory.contains(target.scroll))
                }
            }.wikiDetailCard()
        }
    }

    private func fitRequirement(_ trait: Int, count: Int, needed: Int, squad: PartySquad,
                                roster: [Int: TeammateSave.Teammate], canEdit: Bool) -> some View {
        let name = PartyRules.traitNames[trait]
        let slots = squad.slots.indices.filter { !locks.contains(team * 5 + $0) }
        return WikiDropdown(title: name) {
            HStack {
                Text(name)
                Spacer()
                Text("\(count)/\(needed)").monospacedDigit()
                Image(systemName: count >= needed ? "checkmark" : "person.crop.circle.badge.plus")
                    .foregroundStyle(count >= needed ? Palette.teal : Palette.gold)
            }.font(CodexType.label)
        } rows: { select in
            ForEach(slots, id: \.self) { slot in
                let label = slot == 0 ? "队长" : "\(slot + 1) 号位"
                let member = squad.slots[slot].flatMap { roster[$0]?.name }
                WikiDropdownRow(title: "\(label) · \(member ?? "空位")") {
                    select { choose(slot, trait: trait) }
                }
            }
        }
        .accessibilityHint("选择站位并筛选\(name)队员")
        .disabled(!canEdit || slots.isEmpty)
    }

    private func fitFormation(_ target: PartyRules.Tier, rules: PartyRules) {
        let before = draft
        let source = model
        let destination = team
        let roster = membersByID.mapValues(\.characterID)
        let items = owned
        let fixed = locks
        let allowCrossTeam = cross
        busy = true
        Task {
            defer { busy = false }
            let next = await Task.detached(priority: .userInitiated) {
                FormationFit.plan(before, team: destination, target: target, rules: rules, owned: items,
                                  characters: roster, leaders: source.partyLeaders, unitLimit: source.partyUnitLimit,
                                  leaderLimit: source.partyLeaderLimit, locks: fixed,
                                  forced: source.partyForcedSquads, cross: allowCrossTeam)
            }.value
            guard draft == before, team == destination, locks == fixed, cross == allowCrossTeam,
                  model.fingerprint == source.fingerprint, !changedSource else { return }
            guard let next else {
                notice = "当前无法组成「\(target.name)」。可点击需求按类型换人，或检查固定站位和跨队设置。"
                return
            }
            guard next != before else { notice = "当前小队已适配「\(target.name)」。"; return }
            restoring = nil
            restoreWarnings = []
            previewTeams = [destination]
            proposalSummary = "阵型适配 · \(target.name)"
            proposal = next
        }
    }

    private func formationChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).codexChip(active: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var board: some View {
        let coords = displayedFormation?.positions ?? [2,17,19,48,52]
        return GeometryReader { g in
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(Palette.sidebar)
                ForEach(0..<5, id: \.self) { p in
                    let id = draft[team].slots[p]
                    Button { choose(p) } label: { boardMarker(at: p, member: id) }
                        .draggable(id.map(String.init) ?? "")
                        .dropDestination(for: String.self) { items, _ in
                            guard let value = items.first.flatMap(Int.init), membersByID[value] != nil else { return false }
                            move(value, p); return true
                        }
                        .position(x: g.size.width * (CGFloat(coords[p] & 15)+0.5)/5,
                                  y: g.size.height * (CGFloat(coords[p] >> 4)+0.5)/5)
                }
            }
        }.frame(height: 190)
    }

    private func previewBoard(_ tier: PartyRules.Tier) -> some View {
        Grid(alignment: .top, horizontalSpacing: 2, verticalSpacing: 4) {
            ForEach(0..<5, id: \.self) { y in
                GridRow {
                    ForEach(0..<5, id: \.self) { x in
                        Group {
                            if let position = tier.positions.firstIndex(of: y * 16 + x) {
                                previewPosition(position, rates: tier.rates[position])
                            } else {
                                Color.clear.frame(height: 8)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
        .background(Palette.sidebar, in: .rect(cornerRadius: 10))
    }

    private func previewPosition(_ position: Int, rates: [Int]) -> some View {
        let id = draft[team].slots[position]
        let name = id.flatMap { membersByID[$0]?.name } ?? "空位"
        let changes = rates.indices.filter { rates[$0] != 100 }
        return VStack(spacing: 3) {
            boardMarker(at: position, member: id)
            if changes.isEmpty {
                Text("无变化").foregroundStyle(.secondary)
            }
            ForEach(changes, id: \.self) { stat in
                let delta = rates[stat] - 100
                Text("\(PartyRules.stats[stat])\(delta > 0 ? "+" : "")\(delta)%")
                    .foregroundStyle(delta > 0 ? Color.green : Color.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
        }
        .font(.caption2.monospacedDigit())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(position == 0 ? "队长" : "\(position + 1) 号位")，\(name)")
    }

    private func boardMarker(at position: Int, member id: Int?) -> some View {
        Group {
            if let id, let member = membersByID[id] {
                portrait(member, 34)
                    .overlay(alignment: .bottomTrailing) {
                        if position == 0 { Image(systemName: "crown.fill").font(.caption2).foregroundStyle(.yellow) }
                    }
            } else {
                Image(systemName: "plus.circle.dashed").frame(width: 34, height: 34)
            }
        }
    }

    private func picker(_ p: Int) -> some View {
        NavigationStack {
            List {
                if let id = draft[team].slots[p] {
                    if p != 0 { Button("设为队长") { move(id, 0); position = nil } }
                    Button("移到板凳") { move(nil, p); position = nil }
                }
                WikiChoiceDropdown(title: "筛选", selection: $filter,
                                   options: ["全部", "武技", "术法", "治疗", "复活"], showsTitle: true) { $0 }
                    .listRowBackground(Color.clear)
                WikiChoiceDropdown(title: "阵型类型", selection: $replacementTrait,
                                   options: [nil] + PartyRules.traitNames.indices.map(Optional.some), showsTitle: true) {
                    $0.map { PartyRules.traitNames[$0] } ?? "全部类型"
                }.listRowBackground(Color.clear)
                ForEach(members.filter { m in
                    guard p != 0 || model.partyLeaders.contains(m.id) else { return false }
                    if let trait = replacementTrait {
                        guard let flags = PartyRules.game?.traits[m.characterID], flags.indices.contains(trait),
                              flags[trait] > 0 else { return false }
                    }
                    return matches(m)
                }) { m in
                    Button { move(m.id,p); position = nil } label: {
                        HStack { portrait(m, 38)
                            VStack(alignment: .leading) {
                                Text(m.name + " · " + origin(m.id))
                                Text(CareerProgress.currentJob(id: m.skills.careerID)?.name ?? "未知职业").font(.caption)
                                Text(profiles[m.id]?.arts.joined(separator: "、") ?? "").font(.caption).lineLimit(2)
                            }
                        }
                    }
                }
            }.searchable(text: $search, prompt: "队员、职业或技能").navigationTitle("选择队员")
                .toolbar { Button("关闭") { position = nil } }
        }
    }

    private func matches(_ m: TeammateSave.Teammate) -> Bool {
        guard let profile = profiles[m.id] else { return false }
        let roleMatch = switch filter {
        case "武技": profile.combat > 0
        case "术法": m.skills.arts.keys.contains { (14...20).contains($0/16) }
        case "治疗": profile.healing > 0
        case "复活": profile.revives > 0
        default: true
        }
        return roleMatch && (search.isEmpty || ([m.name,CareerProgress.currentJob(id: m.skills.careerID)?.name ?? ""] + profile.arts).contains { $0.localizedStandardContains(search) })
    }

    private func origin(_ id: Int) -> String {
        draft.firstIndex { $0.slots.contains(id) }.map { TeammateSave.squadTitles[$0] } ?? "板凳"
    }
    private static func effects(_ rates: [Int]) -> String {
        let changes = zip(PartyRules.stats,rates).filter { $0.1 != 100 }.map { "\($0.0) \($0.1 > 100 ? "+" : "")\($0.1-100)%" }
        return changes.isEmpty ? "标准站位" : changes.joined(separator: " · ")
    }
    private func effective(_ family: Int, _ squad: PartySquad) -> PartyRules.Tier? {
        PartyRules.game?.strongest(family: family, characters: squad.slots.compactMap { $0.flatMap { membersByID[$0]?.characterID } }, owned: owned)
    }
    private func normalized(_ value: [PartySquad]) -> [PartySquad] {
        value.map { squad in
            var s = squad
            if let family = PartyRules.game?.tier(s.formation)?.family,
               let tier = effective(family,s) { s.formation = tier.id }
            return s
        }
    }
    private func prepareSeal() {
        guard let base = PartyRules.game?.tiers.first(where: { $0.name == "魔封之阵" }),
              owned.contains(base.scroll) else { notice = "当前存档尚未取得魔封之阵。"; return }
        var next = draft
        var skipped: [String] = []
        var count = 0
        for i in draft.indices where draft[i].slots.contains(where: { $0 != nil }) {
            let title = TeammateSave.squadTitles[i]
            if model.partyForcedSquads.contains(i) {
                skipped.append(title + "（剧情固定）")
            } else if let tier = effective(base.family, draft[i]) {
                if tier.id != draft[i].formation {
                    next[i].formation = tier.id
                    count += 1
                }
            } else {
                skipped.append(title + "（条件不足）")
            }
        }
        let details = skipped.isEmpty ? "" : "\n跳过：" + skipped.joined(separator: "、")
        guard count > 0 else { notice = "没有需要切换的可用小队。" + details; return }
        let stem = "魔封前 " + Date.now.formatted(date: .numeric, time: .standard)
        let names = Set(presets.map(\.name))
        sealName = stem
        var suffix = 2
        while names.contains(sealName) {
            sealName = stem + " (\(suffix))"
            suffix += 1
        }
        sealPlan = SealPlan(before: draft, after: next, fingerprint: model.fingerprint,
                            summary: "将切换 \(count) 支小队，各自使用可用的最高等级。只修改草稿，保留队员和站位。" + details)
    }

    private func applySeal(_ plan: SealPlan, savePreset: Bool) {
        guard !changedSource, model.fingerprint == plan.fingerprint, draft == plan.before else {
            notice = "存档或编队已变化，请重新切换。"
            return
        }
        if savePreset {
            let name = sealName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !presets.contains(where: { $0.name == name }) else {
                notice = "请输入未使用的预设名称，编队未切换。"
                return
            }
            let preset = makePreset(name)
            guard presetsData.isEmpty || (try? JSONDecoder().decode([PartyPreset].self, from: presetsData)) != nil,
                  let encoded = try? JSONEncoder().encode(presets + [preset]) else {
                notice = "预设保存失败，编队未切换。"
                return
            }
            presetsData = encoded
        }
        commit(plan.after)
    }

    private func disband(confirmed: Bool) {
        guard draft.indices.contains(team), draft[team].slots.contains(where: { $0 != nil }) else { return }
        if model.partyForcedSquads.contains(team) {
            notice = "该小队由当前剧情固定。"
            return
        }
        if draft[team].slots.indices.contains(where: { draft[team].slots[$0] != nil && locks.contains(team * 5 + $0) }) {
            notice = "请先解除这队成员的站位固定。"
            return
        }
        guard draft.indices.contains(where: { $0 != team && draft[$0].slots.contains { $0 != nil } }) else {
            notice = "至少要保留一支出战小队。"
            return
        }
        guard confirmed else { confirmingDisband = true; return }
        var next = draft
        next[team].slots = Array(repeating: nil, count: 5)
        commit(next)
    }

    private func move(_ id: Int?, _ p: Int) {
        var next = draft
        PartyRecommendation.exchange(&next, team: team, slot: p, member: id)
        for i in next.indices where next[i].slots[0] == nil {
            if let p = next[i].slots.firstIndex(where: { $0.map(model.partyLeaders.contains) == true }) {
                next[i].slots.swapAt(0,p)
            } else if next[i].slots.contains(where: { $0 != nil }) { notice = "请先为该队设置一名队长。"; return }
        }
        guard locks.allSatisfy({ next[$0/5].slots[$0%5] == draft[$0/5].slots[$0%5] }) else { notice = "请先解除对应站位的固定。"; return }
        if next.enumerated().contains(where: { i, s in
            let ids = s.slots.compactMap { $0 }
            return !ids.isEmpty && (i >= model.partySquadLimit || s.slots[0].map { !model.partyLeaders.contains($0) } == true)
        }) { notice = "请在已开放的小队中选择可担任队长的角色。"; return }
        guard next.contains(where: { $0.slots.contains { $0 != nil } }) else {
            notice = "至少要保留一支出战小队。"
            return
        }
        if next.flatMap(\.slots).compactMap({ $0 }).count > model.partyUnitLimit { notice = "当前最多可出战 \(model.partyUnitLimit) 人，请先移出一人。"; return }
        if model.partyForcedSquads.contains(where: { next[$0] != draft[$0] }) { notice = "该小队由当前剧情固定。"; return }
        commit(normalized(next))
    }
    private func commit(_ next: [PartySquad]) {
        guard next != draft else { return }
        undo.append(draft); redo.removeAll(); draft = next
    }
    private func load(_ source: TeammateSave) async {
        let roster = source.skillSquads.flatMap { $0 } + source.skillReserves
        let data = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: roster.map { ($0.id,PartyMemberProfile($0)) })
        }.value
        guard !Task.isCancelled else { return }
        original = source; draft = source.party; profiles = data; undo = []; redo = []; locks = []; currentRequest = nil
    }
    private func recommend(_ teams: [Int]) {
        guard let rules = PartyRules.game else { return }
        let leaders = model.partyLeaders
        let before = draft, fixed = locks.union(model.partyForcedSquads.flatMap { t in (0..<5).map { t*5+$0 } }), values = profiles, goals = roles, items = owned, other = cross && teams.count == 1
        busy = true
        Task {
            let next = await Task.detached(priority: .userInitiated) {
                PartyRecommendation.build(before, targets: teams, cross: other, roles: goals, locks: fixed, leaders: leaders, profiles: values, owned: items, rules: rules)
            }.value
            busy = false
            guard before == draft, goals == roles else { return }
            if next == before { notice = "当前阵容已符合这次推荐。" } else { restoring = nil; restoreWarnings = []; previewTeams = Set(teams); proposal = normalized(next) }
        }
    }

    private func recommendArcana() {
        guard team < model.partySquadLimit, !model.partyForcedSquads.contains(team),
              let rules = PartyRules.game, let leader = membersByID[arcanaLeader],
              model.partyLeaders.contains(leader.id), arcana.canLead(leader.skills) else {
            notice = arcana.reference?.leader ?? "请指定满足起手条件的队长。"
            return
        }
        let current = draft[team].slots
        let initial = Set(draft.flatMap(\.slots).compactMap { $0 })
        let fixed = current.indices.filter { locks.contains(team * 5 + $0) }
        let unavailable = Set(draft.indices.filter { $0 != team }.flatMap { index in
            draft[index].slots.enumerated().compactMap { slot, id in
                (!cross || slot == 0 || model.partyForcedSquads.contains(index) || locks.contains(index * 5 + slot))
                    ? id : nil
            }
        })
        guard !unavailable.contains(leader.id),
              !fixed.contains(where: { $0 == 0 ? current[$0] != leader.id : current[$0] == leader.id }) else {
            notice = "指定队长的站位无法调整。请检查固定站位、跨队设置或其他小队的队长。"
            return
        }

        let pool = members.filter { $0.id != leader.id && !unavailable.contains($0.id) }
            .sorted { first, second in
                func rank(_ member: TeammateSave.Teammate) -> (Int, Int, Int) {
                    let location = current.contains(member.id) ? 0 : initial.contains(member.id) ? 2 : 1
                    return (location, -(profiles[member.id]?.intelligence ?? 0), member.id)
                }
                return rank(first) < rank(second)
            }
        let learned = Dictionary(uniqueKeysWithValues: pool.map { member in
            (member.id, Set(member.skills.arts.keys.map { $0 / 16 }))
        })
        let candidates = arcana.requirements.enumerated().map { index, categories in
            (index, pool.flatMap { member in
                categories.intersection(learned[member.id] ?? []).sorted().prefix(1).map { (member.id, $0) }
            })
        }.sorted { ($0.1.count, $0.0) < ($1.1.count, $1.0) }
        let maxSize = arcana == .eclipse ? 4 : 5
        let memberNames = membersByID.mapValues(\.name)
        let lockedMembers = Set(fixed.compactMap { current[$0] })
        let blockedEmpty = fixed.filter { current[$0] == nil }.count
        let sizeLimit = min(maxSize, 5 - blockedEmpty)
        var result: [PartySquad]?
        var assignments: [(Int, Int)] = []

        func tryLineup() -> [PartySquad]? {
            var next = draft
            let required = Set(assignments.map { $0.0 }).union(lockedMembers).union([leader.id])
            guard required.count <= sizeLimit else { return nil }
            for index in next.indices where index != team {
                next[index].slots = next[index].slots.map { id in
                    id.flatMap { required.contains($0) ? nil : $0 }
                }
            }
            var slots = current.map { id in id.flatMap { required.contains($0) && $0 != leader.id ? $0 : nil } }
            slots[0] = leader.id
            let openPositions = slots.indices.filter { slots[$0] == nil && !fixed.contains($0) }
            let unplaced = assignments.map { $0.0 }.filter { !slots.contains($0) }
            guard unplaced.count <= openPositions.count else { return nil }
            for (position, id) in zip(openPositions, unplaced) { slots[position] = id }
            next[team].slots = slots

            let active = next.flatMap(\.slots).compactMap { $0 }
            guard active.count <= model.partyUnitLimit,
                  active.filter(model.partyLeaders.contains).count <= model.partyLeaderLimit else { return nil }
            var unitCount = active.count
            var leaderCount = active.filter(model.partyLeaders.contains).count
            for position in 1..<5 where slots[position] == nil && !fixed.contains(position) {
                guard unitCount < model.partyUnitLimit, slots.compactMap({ $0 }).count < sizeLimit,
                      let id = current[position], !slots.contains(id) else { continue }
                let isLeader = model.partyLeaders.contains(id)
                guard !isLeader || leaderCount < model.partyLeaderLimit else { continue }
                slots[position] = id
                unitCount += 1
                if isLeader { leaderCount += 1 }
            }
            next[team].slots = slots
            for index in next.indices where next[index].slots != draft[index].slots {
                let squad = next[index]
                let sameFamily = rules.tier(squad.formation).flatMap { effective($0.family, squad) }
                guard let tier = sameFamily ?? rules.tiers.first(where: { tier in
                    tier.level == 1 && effective(tier.family, squad) != nil
                }).flatMap({ effective($0.family, squad) }) else { return nil }
                next[index].formation = tier.id
            }
            return next
        }

        func assign(_ depth: Int, used: Set<Int>) {
            guard result == nil, used.union(lockedMembers).count + 1 - (lockedMembers.contains(leader.id) ? 1 : 0) <= sizeLimit else { return }
            if depth == candidates.count {
                result = tryLineup()
                return
            }
            for candidate in candidates[depth].1 where !used.contains(candidate.0) {
                assignments.append(candidate)
                assign(depth + 1, used: used.union([candidate.0]))
                if result != nil { return }
                assignments.removeLast()
            }
        }
        assign(0, used: [])
        guard let next = result else {
            notice = "当前阵容无法凑齐「\(arcana.title)」所需的不同施法队员。请检查法术、固定站位、出战上限和跨队设置。"
            return
        }
        let lineup = assignments.map { "\(memberNames[$0.0] ?? "") · \(ArcanaParty.categoryName($0.1))" }
        restoring = nil
        restoreWarnings = []
        previewTeams = [team]
        proposalSummary = (["\(arcana.title) · 队长 \(leader.name)"] + lineup).joined(separator: "\n")
        proposal = next
    }
    private func differences(_ from: [PartySquad], _ to: [PartySquad]) -> [String] {
        guard [from, to].allSatisfy({ squads in
            squads.count == TeammateSave.squadTitles.count && squads.allSatisfy { $0.slots.count == 5 }
        }) else { return [] }
        let roster = membersByID
        func name(_ id: Int?) -> String { id.flatMap { roster[$0]?.name } ?? "空位" }
        return (0..<5).flatMap { i -> [String] in
            let title = TeammateSave.squadTitles[i]
            var rows: [String] = []
            if from[i].formation != to[i].formation { rows.append(title + " · " + (PartyRules.game?.tier(to[i].formation)?.name ?? "阵型变更")) }
            for p in 0..<5 where from[i].slots[p] != to[i].slots[p] {
                let id = to[i].slots[p]
                var line = "\(title) \(p == 0 ? "队长" : "\(p+1)号位")　\(name(from[i].slots[p])) → \(name(id))"
                if let rates = PartyRules.game?.tier(to[i].formation)?.rates[p] { line += "\n" + Self.effects(rates) }
                if p == 0 {
                    for (member, prefix) in [(from[i].slots[p],"卸任"),(id,"上任")] {
                        if let member, let arts = profiles[member]?.leaderArts, !arts.isEmpty {
                            line += "\n" + prefix + "队长技 · " + arts.joined(separator: "、")
                        }
                    }
                }
                rows.append(line)
            }
            return rows
        }
    }
    private func preview(_ next: [PartySquad]) -> some View {
        NavigationStack {
            List {
                if let proposalSummary { Text(proposalSummary) }
                if let restoring {
                    Text("恢复「" + restoring.name + "」")
                    ForEach(0..<5, id: \.self) { i in
                        if restoring.roles[i] != roles[i] {
                            Text(TeammateSave.squadTitles[i] + " · " + restoring.roles[i].rawValue)
                        }
                    }
                    if restoring.locks != locks { Text("恢复固定站位 · \(restoring.locks.count) 个") }
                }
                ForEach(restoreWarnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle") }
                ForEach(differences(draft,next), id: \.self) { Text($0) }
                if differences(draft,next).isEmpty { Text("队员与阵型相同") }
                if restoring == nil && previewTeams.count > 1 {
                    Section("单独采用") { ForEach(previewTeams.sorted(), id: \.self) { i in
                        Button(TeammateSave.squadTitles[i] + "及关联换人") { adopt(team: i, from: next) }
                    } }
                }
            }
                .navigationTitle("编队变更").toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { proposal = nil } }
                    ToolbarItem(placement: .confirmationAction) { Button("采用方案") {
                        commit(next)
                        if let restoring { roles = restoring.roles; locks = restoring.locks.filter { (0..<25).contains($0) } }
                        proposal = nil
                    } }
                }
        }
    }
    private func adopt(team: Int, from next: [PartySquad]) {
        var linked: Set<Int> = [team]
        while true {
            let before = linked
            let ids = Set(linked.flatMap { (draft[$0].slots + next[$0].slots).compactMap { $0 } })
            for i in draft.indices where (draft[i].slots + next[i].slots).compactMap({ $0 }).contains(where: ids.contains) { linked.insert(i) }
            if before == linked { break }
        }
        var accepted = draft
        for i in linked { accepted[i] = next[i] }
        commit(accepted); proposal = nil
    }
    private func makePreset(_ name: String) -> PartyPreset {
        PartyPreset(name: name, squads: draft, characters: membersByID.mapValues(\.characterID), roles: roles, locks: locks)
    }
    private func persist(_ values: [PartyPreset]) {
        if let encoded = try? JSONEncoder().encode(values) { presetsData = encoded }
    }
    private func storePreset() {
        let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { notice = "请输入方案名称。"; return }
        if let id = renaming {
            guard !presets.contains(where: { $0.id != id && $0.name == name }) else { notice = "这个方案名称已经存在。"; return }
            persist(presets.map { entry in var copy = entry; if copy.id == id { copy.name = name }; return copy })
        } else if let same = presets.first(where: { $0.name == name }) { overwrite = same }
        else { persist(presets + [makePreset(name)]) }
    }
    private func applyPreset(_ p: PartyPreset) {
        guard p.squads.count == 5, p.squads.allSatisfy({ $0.slots.count == 5 }), p.roles.count == 5 else { return }
        var missing: [String] = []
        var next = p.squads
        let roster = membersByID
        let byCharacter = Dictionary(grouping: members, by: \.characterID)
        for i in next.indices {
            for k in 0..<5 {
                guard let id = next[i].slots[k], let character = p.characters[id],
                      roster[id]?.characterID != character else { continue }
                if let available = byCharacter[character], available.count == 1 {
                    next[i].slots[k] = available[0].id
                } else {
                    missing.append("\(TeammateSave.squadTitles[i]) \(k+1)号位队员尚未加入或有同名候选")
                    next[i].slots[k] = nil
                }
            }
            if let tier = PartyRules.game?.tier(next[i].formation), !owned.contains(tier.scroll) {
                missing.append(tier.name); next[i].formation = draft[i].formation
            }
        }
        restoring = p; restoreWarnings = missing; previewTeams = Set(0..<5); proposal = normalized(next)
    }

    private func writeParty(_ command: PartyWriteRequest) async throws -> PartyWriteReply {
        if remote { return try await LANSaveTransport.party(command, code: pairingCode, host: host) }
        let bookmark = localBookmark
        return try await Task.detached(priority: .userInitiated) {
            try LocalPartySave.write(command, bookmark: bookmark)
        }.value
    }

    private func prepareWrite() async {
        busy = true; defer { busy = false }
        do {
            var command = PartyWriteRequest(source: model.id, fingerprint: model.fingerprint, squads: draft)
            command.overwriteSource = true
            if let previous = currentRequest, previous.source == command.source,
               previous.fingerprint == command.fingerprint, previous.squads == command.squads { command.id = previous.id }
            let reply = try await writeParty(command)
            guard let slot = reply.slot else { notice = reply.message; return }
            guard slot == command.source else { notice = "Mac 存档桥需要更新才能保存到原存档。"; return }
            guard !changedSource, model.fingerprint == command.fingerprint, draft == command.squads else {
                notice = "编队或存档已变化，请重新预览。"; return
            }
            writeSummary = (["覆盖\(model.label)，并保留修改前的备份。"] + differences(model.party, command.squads)).joined(separator: "\n")
            currentRequest = command.withTarget(slot)
            promptWrite = true
        } catch { notice = error.localizedDescription }
    }
    private func sendWrite() async {
        guard let command = currentRequest else { return }
        guard !changedSource, model.fingerprint == command.fingerprint, draft == command.squads else {
            notice = "编队或存档已变化，请重新预览。"; retryWrite = false; return
        }
        busy = true; defer { busy = false }
        do {
            let reply = try await writeParty(command)
            notice = reply.message; retryWrite = false
            if reply.slot == command.source { onSaved() }
        } catch { notice = error.localizedDescription; retryWrite = remote }
    }
}
