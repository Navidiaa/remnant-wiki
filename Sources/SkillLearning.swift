import Foundation

struct SkillProgress: Sendable {
    struct Experience: Sendable {
        let xp: Int
        let level: Int
    }
    struct Art: Sendable {
        let experience: Experience
        let directionXP: Int
        let stage: Int
        let learned: UInt8
    }
    var categories: [Int: Experience] = [:]
    var arts: [Int: Art] = [:]
    let equippedStyle: Int
    let equippedHands: [UInt32?]
    let equippedWeapons: [Int]
    let equippedArtItems: Set<UInt32>
    let battlePC: Int
    let equipmentFocus: Int
    let characterID: Int
    let careerID, baseStrength, baseIntellect: Int
    let knownActionRows: Set<Int>
    var availableCategories: Set<Int> = []
    static let equippedHandOffsets = [127, 129]

    // Packed SAVE v1 omits pending battle XP. Per-unit indices address each
    // table separately, including the five history flags for every weapon art.
    init(bytes: [UInt8], unit: Int, u16: (Int) -> UInt16, u32: (Int) -> UInt32) {
        // SAVE v1 unit row: main/off-hand records, then accessories and wield style.
        equippedStyle = Int(bytes[unit + 143]) + 1
        battlePC = Int(u16(unit + 6))
        equipmentFocus = Int(bytes[unit + 0x13c])
        characterID = Int(u16(unit + 4))
        // SAVE v1 packs away the live row padding and pending growth fields.
        careerID = Int(u16(unit + 9))
        baseStrength = Int(u16(unit + 45)) / 100
        baseIntellect = Int(u16(unit + 53)) / 100
        equippedHands = Self.equippedHandOffsets.map { offset in
            let index = Int(u16(unit + offset))
            guard index < 808 else { return nil }
            let item = u32(0x29f0c + 120 * index)
            return item >> 16 == 0x7f ? item : nil
        }
        equippedWeapons = equippedHands.compactMap { $0.map { Int($0 & 0xffff) } }
        equippedArtItems = Set(equippedWeapons.map { 0x7f0000 | UInt32($0) }
            + [131, 135, 139].map { u32(unit + $0) })
        // The saved FE record begins with 200 signed action row IDs.
        let usableIndex = Int(u16(unit + 0x18a))
        if usableIndex < 404 {
            let start = 0x13e44c + usableIndex * 1056
            knownActionRows = Set((0..<200).compactMap { slot -> Int? in
                let action = Int(u16(start + slot * 2))
                return action < 2760 ? action : nil
            })
        } else {
            knownActionRows = []
        }
        func record(_ indexOffset: Int, _ base: Int, _ stride: Int, _ count: Int) -> Int? {
            let index = Int(u16(unit + indexOffset))
            return index < count ? base + index * stride : nil
        }
        func experience(_ start: Int) -> Experience {
            Experience(xp: Int(Int32(bitPattern: u32(start))), level: Int(Int8(bitPattern: bytes[start + 4])))
        }
        for (first, count, indexOffset, base, stride) in [
            (1, 7, 0x182, 0xcc38c, 44), (8, 6, 0x184, 0xc8abc, 36),
            (14, 7, 0x186, 0x139edc, 44), (21, 6, 0x188, 0xff8dc, 36)
        ] {
            guard let row = record(indexOffset, base, stride, 404) else { continue }
            for slot in 0..<count {
                let value = experience(row + slot * 6)
                if (1...32).contains(value.level), value.xp >= 0 { categories[first + slot] = value }
            }
        }
        for (first, count, indexOffset, base, stride, rows) in [
            (1, 7, 0x14c, 0x6b09c, 160, 1598), (14, 7, 0x15a, 0x1031ac, 80, 2807),
            (21, 6, 0x168, 0xd08fc, 80, 2406)
        ] {
            for group in 0..<count {
                guard let row = record(indexOffset + group * 2, base, stride, rows) else { continue }
                let category = first + group
                availableCategories.insert(category)
                let flags = first == 1 ? record(0x174 + group * 2, 0xa975c, 80, 1598) : nil
                for slot in 0..<16 {
                    let start = row + slot * (stride / 16)
                    let value = experience(start)
                    guard (1...5).contains(value.level), value.xp >= 0 else { continue }
                    let direction = first == 1 ? experience(start + 5) : Experience(xp: 0, level: 0)
                    var learned: UInt8 = 0
                    if let flags {
                        for stage in 0..<5 where bytes[flags + slot * 5 + stage] == 1 { learned |= 1 << stage }
                    }
                    arts[category * 16 + slot] = Art(experience: value, directionXP: direction.xp,
                                                      stage: direction.level, learned: learned)
                }
            }
        }
    }
}

struct BlueArtLearning: Decodable, Identifiable, Sendable {
    struct EquipmentStep: Decodable, Sendable {
        let id: UInt32
        let name: String
    }

    struct Requirements: Hashable, Sendable {
        let style, weapon: Int?
        let styleLevel, weaponLevel: Int
    }

    struct Candidate: Identifiable, Sendable {
        let id: String
        let forms: [BlueArtLearning]
    }

    let id: Int
    let name, equipment, note, trigger: String
    let item: UInt32?
    let character, style, weapon: Int?
    let styleLevel, weaponLevel: Int
    let learnedRows: [Int]
    let guideID: String?
    let leader: String?
    let recipient, equipmentCharacter: Int?
    let races: [Int]
    let routes: [[EquipmentStep]]
    let weaponArt, scripted: Bool

    static let bundled: [Self] = {
        guard let url = Bundle.main.url(forResource: "blue-art-learning", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: data)) ?? []
    }()

    static let byGuideID = Dictionary(grouping: bundled.compactMap { rule in
        rule.guideID.map { ($0, rule) }
    }, by: { $0.0 }).mapValues { $0.map(\.1) }

    var equipmentRule: String {
        let requirements = [(style, styleLevel), (weapon, weaponLevel)].compactMap { category, level in
            category.map { "\(SkillLearningGuide.names[$0]) Lv.\(level)" }
        }
        return ([equipment].filter { !$0.isEmpty } + requirements).joined(separator: " · ")
    }

    var requirements: Requirements {
        Requirements(style: style, weapon: weapon, styleLevel: styleLevel, weaponLevel: weaponLevel)
    }

    func isEquipped(in progress: SkillProgress) -> Bool {
        item.map(progress.equippedArtItems.contains) ?? true
    }

    func isLearned(in progress: SkillProgress) -> Bool {
        learnedRows.contains(where: progress.knownActionRows.contains)
    }

    func conditions(guide: SkillLearningGuide, progress: SkillProgress) -> [SkillLearningGuide.Condition] {
        [(style, styleLevel), (weapon, weaponLevel)].compactMap { category, level in
            category.map { guide.condition(category: $0, level: level, progress: progress) }
        }
    }

    static func candidates(for progress: SkillProgress, guide: SkillLearningGuide) -> [Candidate] {
        let trackedEquipment = Set(guide.equipmentPaths(for: progress.battlePC).joined())
        let race = guide.battleRaces.indices.contains(progress.battlePC) ? guide.battleRaces[progress.battlePC] : nil
        let matches = bundled.filter { art in
            if let character = art.character, character != progress.battlePC { return false }
            if art.weaponArt {
                if art.isEquipped(in: progress) || progress.knownActionRows.contains(art.id) { return true }
                // Only Rush can freely equip compatible weapons. NPCs grow into their own native loadouts.
                if progress.battlePC != 0 {
                    return art.item.map(trackedEquipment.contains) ?? false
                }
                guard let race, art.races.contains(race),
                      art.equipmentCharacter == nil || art.equipmentCharacter == progress.battlePC else { return false }
                return art.style.map(progress.availableCategories.contains) ?? true
            }
            return art.character != nil || art.recipient == progress.characterID
                || (art.item != nil && art.isEquipped(in: progress)) || art.isLearned(in: progress)
        }
        return Dictionary(grouping: matches) { $0.guideID ?? String($0.id) }.map { id, forms in
            Candidate(id: id, forms: forms.sorted {
                ($0.isEquipped(in: progress) ? 0 : 1, $0.id) < ($1.isEquipped(in: progress) ? 0 : 1, $1.id)
            })
        }.sorted {
            let left = $0.forms[0], right = $1.forms[0]
            return (left.isLearned(in: progress) ? 0 : 1, left.isEquipped(in: progress) ? 0 : 1, $0.id)
                < (right.isLearned(in: progress) ? 0 : 1, right.isEquipped(in: progress) ? 0 : 1, $1.id)
        }
    }
}

struct SkillLearningGuide: Decodable, Sendable {
    struct Form: Decodable {
        let name: String
        let required, weapon, weaponLevel: Int
    }
    struct Definition: Decodable, Identifiable {
        let category, slot, required, weapon, weaponLevel: Int
        let name, note: String
        let curve: [Int]
        let forms: [String: Form]
        var id: Int { category * 16 + slot }
        func form(level: Int, stage: Int) -> Form? {
            guard (-2...2).contains(stage) else { return nil }
            return forms[String(level * 5 + stage + 2)]
        }
    }
    struct Condition: Identifiable {
        let id, level, currentLevel, xp, target: Int
        var gap: Int { currentLevel >= level ? 0 : max(0, target - xp) }
    }
    struct Candidate: Identifiable {
        let definition: Definition
        let conditions: [Condition]
        let equipmentHint: String?
        var id: Int { definition.id }
        var missing: [Condition] { conditions.filter { $0.gap > 0 } }
    }
    let arts: [Definition]
    let thresholds: [[Int]]
    let weaponFamilies: [Int]
    let battleRaces: [Int]
    let battleEquipmentPaths: [[[UInt32]]]
    let equipmentNames: [Int: String]
    let low, high: Int

    func equipmentPaths(for battlePC: Int) -> [[UInt32]] {
        battleEquipmentPaths.indices.contains(battlePC) ? battleEquipmentPaths[battlePC] : []
    }

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "skill-learning", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()
    static let names = ["", "单手持", "单手武器双手持", "二刀持", "双手武器双手持",
                        "四刀持", "单手两手两刀", "双手两手两刀", "剑", "刀", "斧", "锤", "枪", "杖",
                        "突击", "狙击", "工作", "救助", "战术", "战略", "禁咒", "草药", "药酒", "膏药", "炸药", "魔片", "陷阱"]
    func target(_ category: Int, level: Int) -> Int {
        level <= 1 ? 0 : thresholds[level - 1][category - 1] + 1
    }
    func equipmentHint(weapon: Int, progress: SkillProgress) -> String? {
        guard weapon > 0, !progress.equippedWeapons.contains(where: {
            weaponFamilies.indices.contains($0) && weaponFamilies[$0] == weapon
        }) else { return nil }
        return "需装备" + Self.names[weapon] + "类武器"
    }

    func condition(category: Int, level: Int, progress: SkillProgress) -> Condition {
        let group = progress.categories[category]
        return Condition(id: category, level: level, currentLevel: group?.level ?? 0,
                         xp: group?.xp ?? 0, target: target(category, level: level))
    }

    func candidates(in progress: SkillProgress) -> [Candidate] {
        func priority(_ candidate: Candidate) -> (Int, Int, Int, Int) {
            let style = candidate.definition.category
            let matches = (style > 7 || style == progress.equippedStyle) && candidate.equipmentHint == nil
            return (matches ? 0 : 1, candidate.missing.count, candidate.missing.map(\.gap).max() ?? 0, candidate.id)
        }
        return arts.compactMap { art -> Candidate? in
            guard progress.arts[art.id] == nil, art.category != 20, progress.availableCategories.contains(art.category)
            else { return nil }
            var conditions: [Condition] = []
            for (id, level) in [(art.category, art.required), (art.weapon, art.weaponLevel)] where id > 0 {
                guard progress.categories[id] != nil, (1...32).contains(level) else { return nil }
                conditions.append(condition(category: id, level: level, progress: progress))
            }
            return Candidate(definition: art, conditions: conditions,
                             equipmentHint: equipmentHint(weapon: art.weapon, progress: progress))
        }.sorted { priority($0) < priority($1) }
    }
    struct StyleCard: Identifiable {
        let id: Int
        let known: [Definition]
        let next: Candidate?
    }

    func styleCards(in progress: SkillProgress, candidates: [Candidate]) -> [StyleCard] {
        let known = Dictionary(grouping: arts.filter {
            (1...7).contains($0.category) && progress.arts[$0.id] != nil
        }, by: \.category)
        let future = Dictionary(grouping: candidates, by: { $0.definition.category })
        let order = (1...7).sorted {
            ($0 == progress.equippedStyle ? 0 : 1, $0) < ($1 == progress.equippedStyle ? 0 : 1, $1)
        }
        return order.compactMap { style in
            guard progress.categories[style] != nil || known[style] != nil || style == progress.equippedStyle
            else { return nil }
            let skills = (known[style] ?? []).sorted { ($0.required, $0.slot) < ($1.required, $1.slot) }
            return StyleCard(id: style, known: skills, next: future[style]?.first)
        }
    }
    func directionTarget(_ art: SkillProgress.Art, step: Int) -> Int? {
        let stage = art.stage + 2
        guard (0..<5).contains(stage), abs(step) == 1, (0..<5).contains(stage + step) else { return nil }
        return step < 0 ? [0, -high, -low, 1 - low, 1 - high][stage] : [1 - high, 1 - low, low, high, 0][stage]
    }

    func directionGap(_ art: SkillProgress.Art, step: Int) -> Int? {
        guard let target = directionTarget(art, step: step) else { return nil }
        let xp = max(-high, min(high, art.directionXP))
        return max(0, (target - xp) * step)
    }
}

struct SkillLearningProfile: Sendable {
    let guide: SkillLearningGuide
    let progress: SkillProgress
    let routes: [Int]
    let candidates: [Int: [SkillLearningGuide.Candidate]]
    let learned: [Int: [SkillLearningGuide.Definition]]
    let closest: [SkillLearningGuide.Definition]
    let styles: [SkillLearningGuide.StyleCard]
    let blueArts: [BlueArtLearning.Candidate]

    @concurrent static func load(_ progress: SkillProgress) async -> Self? {
        guard !Task.isCancelled, let guide = SkillLearningGuide.bundled else { return nil }
        return Self(guide: guide, progress: progress)
    }

    init(guide: SkillLearningGuide, progress: SkillProgress) {
        self.guide = guide
        self.progress = progress
        blueArts = BlueArtLearning.candidates(for: progress, guide: guide)
        let options = guide.candidates(in: progress)
        candidates = Dictionary(grouping: options, by: { $0.definition.category })
        styles = guide.styleCards(in: progress, candidates: options)
        let known = guide.arts.filter { progress.arts[$0.id] != nil }
        learned = Dictionary(grouping: known.sorted { ($0.required, $0.slot) < ($1.required, $1.slot) }, by: \.category)
        routes = Set(progress.categories.keys.filter { !(8...13).contains($0) })
            .union(known.map(\.category)).union(styles.map(\.id)).sorted()
        let ranked = known.compactMap { def -> (Int, SkillLearningGuide.Definition)? in
            guard let exp = progress.arts[def.id]?.experience, exp.level < 5 else { return nil }
            return (max(0, def.curve[exp.level] - exp.xp), def)
        }.sorted { ($0.0, $0.1.id) < ($1.0, $1.1.id) }
        closest = ranked.prefix(3).map { $0.1 }
    }
}
