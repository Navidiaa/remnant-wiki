import Foundation

enum FormationFit {
    struct Candidate {
        let id: Int
        let flags: [Int]
        let outside: Bool
        let borrowed: Bool
    }

    nonisolated static func plan(_ draft: [PartySquad], team: Int, target: PartyRules.Tier,
                                 rules: PartyRules, owned: Set<UInt32>, characters: [Int: Int],
                                 leaders: Set<Int>, unitLimit: Int, leaderLimit: Int,
                                 locks: Set<Int>, forced: Set<Int>, cross: Bool) -> [PartySquad]? {
        guard draft.indices.contains(team), !forced.contains(team), owned.contains(target.scroll) else { return nil }
        let current = draft[team].slots
        let fixedSlots = Set(current.indices.filter { locks.contains(team * 5 + $0) })
        let fixedIDs = Set(fixedSlots.compactMap { current[$0] })
        let capacity = current.count - fixedSlots.filter { current[$0] == nil }.count
        var donors = [Int: Int]()
        var blocked = Set<Int>()
        for index in draft.indices where index != team {
            for (slot, id) in draft[index].slots.enumerated() {
                guard let id else { continue }
                donors[id] = index
                if !cross || slot == 0 || forced.contains(index) || locks.contains(index * 5 + slot) {
                    blocked.insert(id)
                }
            }
        }
        let fixedCharacters = fixedIDs.compactMap { characters[$0] }
        guard fixedCharacters.count == fixedIDs.count,
              let initialTotals = rules.totals(for: fixedCharacters) else { return nil }
        let candidates = characters.compactMap { id, character -> Candidate? in
            guard !blocked.contains(id), !fixedIDs.contains(id),
                  let flags = rules.traits[character], flags.count == initialTotals.count else { return nil }
            return Candidate(id: id, flags: flags, outside: !current.contains(id), borrowed: donors[id] != nil)
        }.sorted { first, second in
            (first.outside ? 1 : 0, first.borrowed ? 1 : 0, first.id) <
            (second.outside ? 1 : 0, second.borrowed ? 1 : 0, second.id)
        }
        // Each suffix records the available contribution of each trait for an early impossibility check.
        var suffix = Array(repeating: Array(repeating: 0, count: initialTotals.count), count: candidates.count + 1)
        for i in candidates.indices.reversed() {
            suffix[i] = zip(suffix[i + 1], candidates[i].flags).map(+)
        }
        let baseActive = donors.count
        let baseLeaders = donors.keys.filter(leaders.contains).count
        let currentSize = current.compactMap { $0 }.count
        var best: [PartySquad]?
        var bestCost = (Int.max, Int.max, Int.max, Int.max)
        var picked = fixedIDs

        func consider(borrowed: Int, additions: Int) {
            let currentCaptain = current[0].flatMap { picked.contains($0) && leaders.contains($0) ? $0 : nil }
            let captain = fixedSlots.contains(0) ? currentCaptain :
                currentCaptain ?? picked.sorted().first { leaders.contains($0) && !fixedIDs.contains($0) }
            guard let captain else { return }
            let cost = (borrowed, additions, currentSize - (picked.count - additions), captain == current[0] ? 0 : 1)
            guard cost < bestCost else { return }
            var next = draft
            var slots = current.map { id in id.flatMap { picked.contains($0) && $0 != captain ? $0 : nil } }
            slots[0] = captain
            let unplaced = picked.sorted().filter { !slots.contains($0) }
            let free = slots.indices.filter { slots[$0] == nil && !fixedSlots.contains($0) }
            guard unplaced.count <= free.count else { return }
            for (position, id) in zip(free, unplaced) { slots[position] = id }
            next[team] = PartySquad(slots: slots, formation: target.id)
            for index in Set(picked.compactMap { donors[$0] }) {
                next[index].slots = next[index].slots.map { id in id.flatMap { picked.contains($0) ? nil : $0 } }
                let remaining = next[index].slots.compactMap { $0 }.compactMap { characters[$0] }
                guard remaining.count == next[index].slots.compactMap({ $0 }).count,
                      let originalTier = rules.tier(draft[index].formation) else { return }
                if let tier = rules.strongest(family: originalTier.family, characters: remaining, owned: owned) {
                    next[index].formation = tier.id
                } else {
                    // Leave squads in their existing family so adapting one team does not select a new formation for another.
                    return
                }
            }
            bestCost = cost
            best = next
        }

        func search(_ start: Int, totals: [Int], borrowed: Int, additions: Int,
                    newActive: Int, newLeaders: Int) {
            guard (borrowed, additions) <= (bestCost.0, bestCost.1),
                  baseActive + newActive <= unitLimit, baseLeaders + newLeaders <= leaderLimit,
                  target.needs.indices.allSatisfy({
                      totals[$0] + min(suffix[start][$0], capacity - picked.count) >= target.needs[$0]
                  }) else { return }
            if zip(totals, target.needs).allSatisfy({ $0 >= $1 }) {
                consider(borrowed: borrowed, additions: additions)
            }
            guard picked.count < capacity else { return }
            for index in start..<candidates.count {
                let entry = candidates[index]
                picked.insert(entry.id)
                search(index + 1, totals: zip(totals, entry.flags).map(+),
                       borrowed: borrowed + (entry.borrowed ? 1 : 0),
                       additions: additions + (entry.outside ? 1 : 0),
                       newActive: newActive + (entry.borrowed ? 0 : 1),
                       newLeaders: newLeaders + (!entry.borrowed && leaders.contains(entry.id) ? 1 : 0))
                picked.remove(entry.id)
            }
        }
        search(0, totals: initialTotals, borrowed: 0, additions: 0, newActive: fixedIDs.count,
               newLeaders: fixedIDs.filter(leaders.contains).count)
        return best
    }
}

enum ArcanaParty: String, CaseIterable {
    case blackHole = "black-hole", whiteHole = "white-hole", animalcule
    case water = "rejuvenating-water", eclipse = "fatal-eclipse", flare = "crimson-flare"

    var reference: EbookReference.Arcana? { EbookReference.bundled?.arcana.first { $0.id == rawValue } }
    var title: String { reference?.title ?? rawValue }

    private var starter: (category: Int, slot: Int, level: Int) {
        switch self {
        case .blackHole: (14, 0, 5)
        case .whiteHole: (15, 0, 5)
        case .animalcule: (16, 0, 5)
        case .water: (17, 0, 5)
        case .eclipse: (18, 1, 5)
        case .flare: (14, 6, 1)
        }
    }

    var requirements: [Set<Int>] {
        switch self {
        case .blackHole: [[14, 15], [14, 15]]
        case .whiteHole: [[14, 15], [14, 15], [14, 15]]
        case .animalcule: [[16], [16], [16]]
        case .water: [[17], [17], [17]]
        case .eclipse: [[16], [14], [15]]
        case .flare: [[14], [16], [18], [15]]
        }
    }

    func canLead(_ skills: SkillProgress) -> Bool {
        let rule = starter
        return (skills.arts[rule.category * 16 + rule.slot]?.experience.level ?? 0) >= rule.level
    }

    static func categoryName(_ category: Int) -> String {
        switch category {
        case 14: "突击"
        case 15: "狙击"
        case 16: "工作"
        case 17: "救助"
        case 18: "战术"
        default: ""
        }
    }
}

enum PartyRole: String, CaseIterable, Codable, Sendable {
    case balanced = "均衡", mystic = "术法输出", combat = "物理输出", support = "治疗支援", guardRole = "耐久"
}

struct PartyMemberProfile: Sendable {
    let id: Int
    let character: Int
    let intelligence, strength, hp, attacks, combat, healing, revives: Int
    let arts, leaderArts: [String]

    init(_ member: TeammateSave.Teammate) {
        id = member.id
        character = member.characterID
        let attributes = Dictionary(uniqueKeysWithValues: member.details.attributes.map { ($0.id, $0.value) })
        intelligence = attributes["智力"] ?? member.skills.baseIntellect
        strength = attributes["力量"] ?? member.skills.baseStrength
        hp = attributes["HP"] ?? 0
        let learned = SkillLearningGuide.bundled?.arts.filter { member.skills.arts[$0.id] != nil } ?? []
        arts = learned.map(\.name)
        let attack = learned.filter { [14, 15, 20].contains($0.category) }
        attacks = attack.reduce(0) { $0 + (member.skills.arts[$1.id]?.experience.level ?? 0) }
        combat = learned.filter { $0.category == member.skills.equippedStyle }.reduce(0) {
            $0 + (member.skills.arts[$1.id]?.experience.level ?? 0)
        }
        healing = learned.filter { [17, 21].contains($0.category) }.count
        revives = learned.filter { ["复活", "复活药", "强力复活药", "生命之吻", "重生"].contains($0.name) }.count
        leaderArts = Array(Set(BlueArtLearning.bundled.filter {
            $0.isLearned(in: member.skills) && $0.isEquipped(in: member.skills)
            && $0.leader?.contains("队长") == true && $0.leader?.contains("无需") == false
        }.map(\.name))).sorted()
    }

    func score(_ role: PartyRole, rates: [Int], leader: Bool) -> Int {
        let spell = (intelligence * rates[5] / 100 + 12 * attacks) * rates[2] / 100
        let melee = (strength * rates[4] / 100 + 9 * combat) * rates[0] / 100
        let support = healing * 18 + min(1,revives) * 65
        let defense = hp * (rates[1] + rates[3]) / 4000
        let value = switch role {
        case .mystic: (attacks > 0 ? spell : 0) + defense / 5
        case .combat: melee + defense / 5
        case .support: support * 3 + defense + intelligence / 3
        case .guardRole: defense * 3 + support
        case .balanced: max(melee, spell) + support + defense
        }
        return value + (leader ? leaderArts.count * 25 : 0)
    }
}

enum PartyRecommendation {
    static func formation(for squad: PartySquad, role: PartyRole, options: [PartyRules.Tier],
                          profiles: [Int: PartyMemberProfile]) -> PartyRules.Tier? {
        options.max { first, second in
            let firstScore = score(squad, role: role, tier: first, profiles: profiles)
            let secondScore = score(squad, role: role, tier: second, profiles: profiles)
            return (firstScore, first.id == squad.formation ? 1 : 0, -first.id)
                < (secondScore, second.id == squad.formation ? 1 : 0, -second.id)
        }
    }

    private static func score(_ squad: PartySquad, role: PartyRole, tier: PartyRules.Tier,
                              profiles: [Int: PartyMemberProfile]) -> Int {
        squad.slots.enumerated().reduce(0) { total, slot in
            let member = slot.element.flatMap { profiles[$0] }
            return total + (member?.score(role, rates: tier.rates[slot.offset], leader: slot.offset == 0) ?? 0)
        }
    }

    static func build(_ original: [PartySquad], targets: [Int], cross: Bool, roles: [PartyRole],
                      locks: Set<Int>, leaders: Set<Int>, profiles: [Int: PartyMemberProfile], owned: Set<UInt32>,
                      rules: PartyRules) -> [PartySquad] {
        var result = original
        let occupied = original.flatMap(\.slots).compactMap { $0 }
        var pool = Set(profiles.keys).subtracting(occupied)
        for team in original.indices where targets.contains(team) || cross {
            for (slot, id) in original[team].slots.enumerated() where !locks.contains(team*5+slot) {
                if let id { pool.insert(id) }
            }
        }
        for team in targets {
            let positions = original[team].slots.indices.filter { original[team].slots[$0] != nil && !locks.contains(team*5+$0) }
            guard !positions.isEmpty else { continue }
            let role = roles[team]
            let ownedTiers = rules.tiers.filter { owned.contains($0.scroll) }
            var bestValue = Int.min
            var best = original[team]
            for family in Set(ownedTiers.map(\.family)).sorted() {
                guard let base = ownedTiers.first(where: { $0.family == family }) else { continue }
                var proposed = original[team]
                var available = pool
                for p in positions {
                    let rates = base.rates[p]
                    let chosen = available.filter { p != 0 || leaders.contains($0) }.sorted().max {
                        func rank(_ id: Int) -> Int {
                            (profiles[id]?.score(role, rates: rates, leader: p == 0) ?? 0) * 2
                                + (original[team].slots[p] == id ? 1 : 0)
                        }
                        return rank($0) < rank($1)
                    }
                    proposed.slots[p] = chosen
                    if let chosen { available.remove(chosen) }
                }
                let members = proposed.slots.compactMap { $0 }.compactMap { profiles[$0] }
                guard let tier = rules.strongest(family: family, characters: members.map(\.character), owned: owned) else { continue }
                proposed.formation = tier.id
                let total = score(proposed, role: role, tier: tier, profiles: profiles)
                let value = total * 4 + (members.contains { $0.revives > 0 } ? 100 : 0) + (proposed.formation == original[team].formation ? 1 : 0)
                if value > bestValue { bestValue = value; best = proposed }
            }
            // A swap moves the displaced member to the donor squad in the same transaction.
            for p in positions {
                guard let id = best.slots[p] else { continue }
                exchange(&result, team: team, slot: p, member: id)
                pool.remove(id)
            }
            result[team].formation = best.formation
        }
        return result
    }

    static func exchange(_ squads: inout [PartySquad], team: Int, slot: Int, member: Int?) {
        let old = squads[team].slots[slot]
        if let member {
            for i in squads.indices {
                if let p = squads[i].slots.firstIndex(of: member) { squads[i].slots[p] = old; break }
            }
        }
        squads[team].slots[slot] = member
    }
}
