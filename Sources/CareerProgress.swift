import SwiftUI

struct CareerProgress {
    struct Job: Decodable, Identifiable {
        let id, family, group, rank, stage, flags, strength, intellect, spellCount, spellLevel: Int
        let name: String
        let canRankUp: Bool
        let skills: [Int]
        let rewards: [String]

        var fixed: Bool { flags & 0x8000 != 0 }
        var category: String {
            switch group {
            case 1: "战士系"
            case 2: "道具战士系"
            case 3: "道具系"
            case 4: "魔战士系"
            case 5: "术士系"
            default: "特殊系"
            }
        }
    }

    struct Check: Identifiable {
        let name, display: String
        let fraction: Double
        var id: String { name }
        var met: Bool { fraction >= 1 }
    }

    struct Candidate: Identifiable {
        let job: Job
        let checks: [Check]
        var routeCheck: Check?
        var id: Int { job.id }
        var met: Bool { checks.allSatisfy(\.met) }
        var completedChecks: Int { checks.count(where: \.met) }
        var deficit: Double { checks.reduce(0) { $0 + 1 - $1.fraction } }
        var status: String {
            if !met { return "尚有职业条件未达成" }
            if let routeCheck, !routeCheck.met { return "已满足职业条件 · " + routeCheck.name + "未满足" }
            return "已满足职业条件 · 以战斗结算为准"
        }
    }

    private struct Rules: Decodable {
        let jobs: [Job]
        let awakening: Set<Int>
    }

    private static let rules: Rules? = {
        guard let url = Bundle.main.url(forResource: "career-progress", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Rules.self, from: data)
    }()

    static func currentJob(id: Int) -> Job? {
        rules?.jobs.first { $0.id == id }
    }

    let current: Job
    let next: Candidate?
    let winners: [Candidate]
    let alternatives: [Candidate]
    let strength, intellect: Int

    init?(_ progress: SkillProgress) {
        guard let rules = Self.rules else { return nil }
        self.init(progress, jobs: rules.jobs, awakening: rules.awakening)
    }

    // Save values are fed through the same tests as the in-game class-route panel.
    init?(_ progress: SkillProgress, jobs: [Job], awakening: Set<Int>) {
        guard let current = jobs.first(where: { $0.id == progress.careerID }) else { return nil }
        self.current = current
        strength = progress.baseStrength
        intellect = progress.baseIntellect
        let skill = (0...26).map { progress.categories[$0]?.level ?? 0 }
        let groups = [1...7, 8...13, 14...19, 21...26]
        let totals = groups.map { $0.reduce(0) { $0 + skill[$1] } }
        let awakened = progress.knownActionRows.intersection(awakening).count

        func numeric(_ name: String, _ have: Int, _ need: Int) -> Check {
            let gap = max(0, need - have)
            let display = gap > 0 ? "\(have) / \(need) · 还差 \(gap)" : "\(have) / \(need)"
            return Check(name: name, display: display, fraction: need == 0 ? 1 : min(1, Double(have) / Double(need)))
        }

        func candidate(_ job: Job) -> Candidate {
            let same = job.family == current.family
            let stats = [numeric("力量", progress.baseStrength, job.strength),
                         numeric("智力", progress.baseIntellect, job.intellect)]
            var checks = zip(stats, [job.strength, job.intellect]).filter { $0.1 > 0 }.map(\.0)
            if job.flags & 1 != 0 {
                let passing = stats.map(\.fraction).max() ?? 0
                if checks.count == 2 {
                    checks = [Check(name: "力量或智力", display: stats.map { "\($0.name) \($0.display)" }.joined(separator: " · "), fraction: passing)]
                } else if passing == 1 {
                    checks = []
                }
            }
            if same && job.flags & 0x4000 == 0 { return Candidate(job: job, checks: checks) }

            for (index, range) in groups.enumerated() {
                let requirements = range.compactMap { id -> Check? in
                    let need = job.skills[id - 1], have = skill[id]
                    guard need > 0 else { return nil }
                    let name = SkillLearningGuide.names[id]
                    if need == 254 || need == 255 {
                        let peers = range.filter { $0 != id && skill[$0] > 0 }
                        let label = need == 254 ? "显著" : "最高"
                        let minimum: Int
                        if same || peers.isEmpty { minimum = 1 }
                        else if need == 254 { minimum = (totals[index] - have) / peers.count + 1 }
                        else { minimum = peers.map { skill[$0] }.max() ?? 1 }
                        let gap = max(0, minimum - have)
                        let detail = gap == 0 ? "" : " · 还差 \(gap) 级"
                        return Check(name: name, display: "Lv.\(have) / \(minimum) · 需" + label + detail,
                                     fraction: min(1, Double(have) / Double(minimum)))
                    }
                    return numeric(name, have, need)
                }
                if requirements.count > 1 && job.flags & (2 << index) != 0 {
                    checks.append(Check(name: ["持法", "武器", "法术", "道具"][index] + "任选一项",
                                        display: requirements.map { "\($0.name) \($0.display)" }.joined(separator: " · "),
                                        fraction: requirements.map(\.fraction).max() ?? 0))
                } else {
                    checks += requirements
                }
            }
            if job.spellCount > 0 {
                checks.append(numeric("达到 Lv.\(job.spellLevel) 的法术系", groups[2].count { skill[$0] >= job.spellLevel }, job.spellCount))
            }
            let balance = job.flags & 0x300
            if !same && balance != 0 {
                checks.append(Self.balanceCheck(balance, magic: totals[2], items: totals[3]))
            }
            if job.flags & 0x400 != 0 {
                checks.append(Check(name: "觉醒技能", display: "\(awakened) / 6", fraction: awakened == 6 ? 1 : min(5.0 / 6, Double(awakened) / 6)))
            }
            return Candidate(job: job, checks: checks)
        }

        let legal = current.fixed ? [] : jobs.filter { job in
            !job.fixed && (1...5).contains(job.group) &&
                (job.family == current.family ? job.stage > current.stage : job.rank > current.rank)
        }
        let all = legal.map(candidate)
        next = all.filter { $0.job.family == current.family }.min { $0.job.stage < $1.job.stage }
        let eligible = all.filter(\.met)
        let eligibleGroups = Set(eligible.map { $0.job.group })
        let selected = Self.selectGroup(current: current.group, strength: strength, intellect: intellect,
                                        weapon: totals[1], magic: totals[2], items: totals[3], eligible: eligibleGroups)
        func canCross(from source: Int, to destination: Int?) -> Bool {
            (source == 1 && destination == 5) || (source == 5 && destination == 1)
        }
        let cross = canCross(from: current.group, to: selected)
        let mayAdvance = current.canRankUp || cross
        let contenders = eligible.filter { mayAdvance ? $0.job.group == selected : $0.job.family == current.family }
        let best = contenders.max { (mayAdvance ? $0.job.rank : 0, $0.job.stage) < (mayAdvance ? $1.job.rank : 0, $1.job.stage) }
        let winners = contenders.filter { $0.job.stage == best?.job.stage && (!mayAdvance || $0.job.rank == best?.job.rank) }

        let skillNames = ["武器", "法术", "道具"]
        let selectionTotals = Array(totals.dropFirst())
        let totalsLabel = zip(skillNames, selectionTotals).map { "\($0) \($1)" }.joined(separator: " · ")
        let attributeMargin = (progress.baseStrength + progress.baseIntellect) / 20 + 1
        let attributeGap = progress.baseStrength - progress.baseIntellect
        func attributePriority(for group: Int?) -> String? {
            if group == 1, attributeGap > attributeMargin {
                return "力量领先智力 \(attributeGap) 点，超过 \(attributeMargin) 点的分界，优先战士系"
            }
            if group == 5, -attributeGap > attributeMargin {
                return "智力领先力量 \(-attributeGap) 点，超过 \(attributeMargin) 点的分界，优先术士系"
            }
            return nil
        }

        // Forecast each group with its candidate admitted to selection, even if its entry checks are pending.
        let targetGroups = Set(all.filter { $0.job.family != current.family }.map { $0.job.group })
        var routeForecasts: [Int: (group: Int?, options: [Check])] = [:]
        for targetGroup in targetGroups {
            let groupsWithCandidate = eligibleGroups.union([targetGroup])
            func select(_ skillTotals: [Int]) -> Int? {
                Self.selectGroup(current: current.group, strength: progress.baseStrength, intellect: progress.baseIntellect,
                                 weapon: skillTotals[0], magic: skillTotals[1], items: skillTotals[2], eligible: groupsWithCandidate)
            }
            let forecast = select(selectionTotals)
            guard forecast != targetGroup, attributePriority(for: forecast) == nil else {
                routeForecasts[targetGroup] = (forecast, [])
                continue
            }
            var options: [Check] = []
            for index in selectionTotals.indices {
                let have = selectionTotals[index]
                let maximum = groups[index + 1].count * 32
                guard have < maximum else { continue }
                var projected = selectionTotals
                if let target = ((have + 1)...maximum).first(where: { level in
                    projected[index] = level
                    return select(projected) == targetGroup
                }) {
                    let name = skillNames[index]
                    options.append(Check(name: name,
                        display: "\(name)熟练度合计 \(have) / \(target) · 还差 \(target - have) 级",
                        fraction: Double(have) / Double(target)))
                }
            }
            routeForecasts[targetGroup] = (forecast, options)
        }

        func showRoute(_ candidate: Candidate) -> Candidate {
            var candidate = candidate
            let target = candidate.job
            if target.family == current.family { return candidate }
            let stageAllowsTransfer = current.canRankUp || canCross(from: current.group, to: target.group)
            let forecast = routeForecasts[target.group]
            let selectionMatches = forecast?.group == target.group
            let meetsRoute = stageAllowsTransfer && selectionMatches
            let actualGroup = jobs.first { $0.group == selected }?.category
            let currentSelection = actualGroup.map { "当前选系为\($0)" } ?? "当前未选出可转职业系"
            var details = meetsRoute && !candidate.met ? [totalsLabel] : [currentSelection, totalsLabel]
            if !stageAllowsTransfer { details.append("当前阶段须先在本职业内晋级") }
            if !candidate.met {
                details.append("以下按本职业达到入职条件、其余当前数据不变估算")
            }
            let options = forecast?.options ?? []
            if selectionMatches {
                if !candidate.met || !stageAllowsTransfer {
                    details.append(current.group == target.group
                        ? "当前已属\(target.category)，满足前置条件后预计可沿本系转职"
                        : "按当前属性和熟练度，满足前置条件后预计可选入\(target.category)")
                }
            } else if let priority = attributePriority(for: forecast?.group) {
                details.append(priority)
            } else if !options.isEmpty {
                if candidate.met { details.append("按其余熟练度、属性和可转职业保持当前值估算") }
                details += options.map(\.display)
            } else {
                details.append("按当前属性和可转职业，单练一类熟练度无法进入\(target.category)")
            }
            candidate.routeCheck = Check(name: "\(target.category)选系", display: details.joined(separator: "\n"),
                                         fraction: meetsRoute ? 1 : options.map(\.fraction).max() ?? 0)
            return candidate
        }

        self.winners = winners.map(showRoute)
        let shown = Set(winners.map(\.id) + [next?.id].compactMap { $0 })
        alternatives = all.filter { $0.job.family != current.family && $0.job.stage == 1 && !shown.contains($0.id) }
            .sorted { ($0.deficit, $0.job.rank, $0.job.id) < ($1.deficit, $1.job.rank, $1.job.id) }
            .map(showRoute)
    }

    static func balanceCheck(_ balance: Int, magic: Int, items: Int) -> Check {
        func margin(_ a: Int, _ b: Int) -> Int { (a + b) / 20 + 1 }
        let totals = "法术 \(magic) · 道具 \(items)"
        let threshold = margin(magic, items)
        if balance == 0x300 {
            let gap = abs(magic - items)
            var increase = 0
            while gap - increase > margin(max(magic, items), min(magic, items) + increase) { increase += 1 }
            let lower = magic < items ? "法术" : "道具"
            let detail = increase == 0 ? "" : " · \(lower)合计还差 \(increase) 级"
            return Check(name: "法术与道具均衡", display: "\(totals) · 差值最多 \(threshold) 级" + detail,
                         fraction: increase == 0 ? 1 : 0)
        }
        let isMagic = balance == 0x100
        let subject = isMagic ? "法术" : "道具"
        let higher = isMagic ? magic : items
        let other = isMagic ? items : magic
        var increase = 0
        while higher + increase - other <= margin(higher + increase, other) { increase += 1 }
        let detail = increase == 0 ? "" : " · \(subject)合计还差 \(increase) 级（练到 \(higher + increase)）"
        let opponent = isMagic ? "道具" : "法术"
        return Check(name: subject + "领先" + opponent, display: "\(totals) · 至少领先 \(threshold + 1) 级" + detail,
                     fraction: increase == 0 ? 1 : 0)
    }

    private static func minimumItemTotal(weapon: Int, magic: Int) -> Int {
        // Items must strictly exceed the average of the three totals.
        (weapon + magic) / 2 + 1
    }

    private static func selectGroup(current: Int, strength: Int, intellect: Int,
                                    weapon: Int, magic: Int, items: Int, eligible: Set<Int>) -> Int? {
        let margin = (strength + intellect) / 20 + 1
        if strength - intellect > margin, eligible.contains(1) { return 1 }
        if intellect - strength > margin, eligible.contains(5) { return 5 }
        let total = weapon + magic + items
        let w = weapon * 3 > total, m = magic * 3 > total
        let i = items >= minimumItemTotal(weapon: weapon, magic: magic)
        let dominant = [w, m, i].count { $0 }
        if w, dominant == 1, eligible.contains(1) { return 1 }
        if m, dominant == 1, eligible.contains(5) { return 5 }
        if i, eligible.contains(3) { return 3 }
        if dominant == 0 || (m && dominant != 1), eligible.contains(4) { return 4 }
        if i, eligible.contains(2) { return 2 }
        return eligible.contains(current) ? current : nil
    }
}

struct CareerProgressDetail: View {
    let progress: SkillProgress

    @AppStorage private var pinnedID: Int

    init(progress: SkillProgress) {
        self.progress = progress
        _pinnedID = AppStorage(wrappedValue: -1, "career.pinned.\(progress.characterID)")
    }

    var body: some View {
        if let career = CareerProgress(progress) {
            let routeCandidate = career.alternatives.first { $0.met && $0.routeCheck?.met == false }
            let featured = career.winners.isEmpty ? routeCandidate ?? career.next ?? career.alternatives.first : nil
            let winners = career.winners.filter { $0.id != pinnedID }
            let pinned = career.winners.first { $0.id == pinnedID }
                ?? career.alternatives.first { $0.id == pinnedID }
                ?? (career.next?.id == pinnedID ? career.next : nil)
            if career.current.id == pinnedID {
                currentCard(career)
            } else if let pinned {
                let winner = career.winners.contains { $0.id == pinnedID }
                let title = winner ? "最可能解锁" : pinned.id == career.next?.id ? "本职业下一阶段" : "转职候选"
                Text(title).font(CodexType.title)
                candidateCard(pinned, status: winner ? "条件已达标 · 以战斗结算为准" : pinned.status)
            }
            if !winners.isEmpty {
                Text(career.winners.count > 1 ? "最可能解锁 · 并列候选" : "最可能解锁").font(CodexType.title)
                ForEach(winners) { candidate in
                    candidateCard(candidate, status: "条件已达标 · 以战斗结算为准")
                }
            } else if !career.current.fixed, let featured, featured.id != pinnedID {
                Text(featured.id == routeCandidate?.id ? "已达入职条件" : featured.id == career.next?.id ? "优先培养" : "条件最接近")
                    .font(CodexType.title)
                candidateCard(featured, status: featured.status)
            }

            if career.current.id != pinnedID {
                currentCard(career)
            }

            if let next = career.next, next.id != pinnedID, !career.winners.contains(where: { $0.id == next.id }), featured?.id != next.id {
                Text("本职业下一阶段").font(CodexType.title)
                candidateCard(next, status: next.met ? "阶段条件已达标" : "晋级条件")
            } else if career.next == nil {
                Text(career.current.fixed ? "固定职业没有常规转职路线。" : "当前职业已达最高阶段。")
                    .font(CodexType.body).foregroundStyle(Palette.secondaryInk)
            }

            let others = career.alternatives.filter { $0.id != featured?.id && $0.id != pinnedID }
            if !others.isEmpty {
                DisclosureGroup("其他转职候选（\(others.count)）") {
                    ForEach(others) { candidate in
                        candidateCard(candidate, status: candidate.status)
                            .padding(.top, 6)
                    }
                }
                .wikiDetailCard()
            }
        } else {
            ContentUnavailableView("职业资料无法读取", systemImage: "person.badge.shield.checkmark")
        }
    }

    private func currentCard(_ career: CareerProgress) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("当前职业").font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            jobHeader(career.current)
            Text(career.current.fixed ? "固定职业" : "\(career.current.category) · 第 \(career.current.rank) 阶 · 阶段 \(career.current.stage)")
                .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            Text("基础力量 \(career.strength) · 基础智力 \(career.intellect)").font(CodexType.body)
            CareerRewardText(rewards: career.current.rewards)
            Text("转职或升阶后，以当前职业和阶级的奖励为准。已学招式、等级和经验会保留。")
                .font(CodexType.small).foregroundStyle(Palette.secondaryInk)
        }
        .wikiDetailCard()
    }

    private func jobHeader(_ job: CareerProgress.Job) -> some View {
        let pinned = pinnedID == job.id
        return HStack {
            Text(job.name).font(CodexType.title)
            Spacer(minLength: 8)
            Button {
                pinnedID = pinned ? -1 : job.id
            } label: {
                Label(pinned ? "已固定" : "固定", systemImage: pinned ? "pin.fill" : "pin")
                    .font(CodexType.label.weight(.semibold))
                    .foregroundStyle(pinned ? Palette.blue : Palette.secondaryInk)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel((pinned ? "取消固定" : "固定") + job.name)
        }
    }

    private func candidateCard(_ candidate: CareerProgress.Candidate, status: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            jobHeader(candidate.job)
            Text(status).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
            if !candidate.checks.isEmpty {
                let title = "职业条件 \(candidate.completedChecks) / \(candidate.checks.count) 项"
                Text(title).font(CodexType.small.weight(.semibold))
                ProgressView(value: Double(candidate.completedChecks), total: Double(candidate.checks.count))
                    .tint(candidate.met ? Palette.teal : Palette.blue)
                    .accessibilityLabel(title)
            }
            ForEach(candidate.checks + [candidate.routeCheck].compactMap { $0 }) { check in
                VStack(alignment: .leading, spacing: 3) {
                    Label(check.name, systemImage: check.met ? "checkmark.circle.fill" : "circle")
                        .font(CodexType.body).foregroundStyle(check.met ? Palette.teal : Palette.ink)
                    Text(check.display).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                    ProgressView(value: check.fraction).tint(check.met ? Palette.teal : Palette.blue)
                        .accessibilityLabel(check.name)
                }
            }
            CareerRewardText(rewards: candidate.job.rewards)
        }
        .wikiDetailCard()
    }

}

private enum CareerRewardSkill: String, Identifiable {
    case hotBlooded = "热血"
    case esoteric = "深奥"
    case survivalist = "生存者"
    case medic = "医师"
    case defender = "防御者"
    case duelist = "决斗者"
    case commander = "指挥官"
    case sideOn = "边路确保"
    case ambush = "背面确保"
    case safety = "无法秒杀"
    case fatalBlow = "致死打击"

    var id: String { rawValue }

    init?(reward: String) {
        let prefix = "技能 ["
        guard reward.hasPrefix(prefix), reward.hasSuffix("]") else { return nil }
        self.init(rawValue: String(reward.dropFirst(prefix.count).dropLast()))
    }

    var explanation: String {
        switch self {
        case .hotBlooded: "当队长时，小队更容易出现使用武技的指令。"
        case .esoteric: "当队长时，小队更容易出现使用法术的指令。"
        case .survivalist: "当队长时，小队更容易出现使用道具技的指令。"
        case .medic: "当队长时，小队更容易出现恢复体力等回复指令。能用哪些招式取决于队员已学的技能和可用资源。"
        case .defender: "当队长时，小队可获得防御指令，集中防守并提高本回合的防御。"
        case .duelist: "当队长时，小队可选择原地待命，受到攻击时迎战。"
        case .commander: "当队长时，小队可等待友军与敌人接战后从侧翼攻击。两侧都有人时可绕到背后。"
        case .sideOn: "当队长时，如果目标已被友军正面牵制，小队有机会直接从侧翼攻击。"
        case .ambush: "当队长时，如果目标已被友军正面牵制，小队有机会直接背袭，省去先占领两侧的步骤。"
        case .safety: "持有者本人免疫即死。担任队员时也生效。"
        case .fatalBlow: "成功施加时可解除目标的即死免疫，使其随后可能被即死。"
        }
    }
}

private struct CareerRewardText: View {
    let rewards: [String]
    @State private var selectedSkill: CareerRewardSkill?

    private var rewardText: AttributedString {
        guard !rewards.isEmpty else { return AttributedString("职业奖励 · 无额外奖励") }
        var result = AttributedString("职业奖励 · ")
        let entries = rewards.flatMap { $0.components(separatedBy: "、") }
        for (index, entry) in entries.enumerated() {
            if index > 0 { result += AttributedString("、") }
            guard let skill = CareerRewardSkill(reward: entry) else {
                result += AttributedString(entry)
                continue
            }
            var address = URLComponents()
            address.scheme = "career-reward"
            address.path = "/" + skill.rawValue
            var link = AttributedString("? " + entry)
            link.link = address.url
            link.foregroundColor = Palette.blue
            link.underlineStyle = .single
            result += link
        }
        return result
    }

    var body: some View {
        Text(rewardText)
            .font(CodexType.body)
            .foregroundStyle(Palette.gold)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "career-reward",
                      let skill = CareerRewardSkill(rawValue: String(url.path.dropFirst())) else { return .discarded }
                selectedSkill = skill
                return .handled
            })
            .popover(item: $selectedSkill) { skill in
                VStack(alignment: .leading, spacing: 8) {
                    Text(skill.rawValue).font(CodexType.title)
                    Text(skill.explanation).font(CodexType.body)
                }
                .padding(16)
                .frame(width: 240, alignment: .leading)
                .foregroundStyle(Palette.ink)
                .presentationCompactAdaptation(.popover)
            }
    }
}
