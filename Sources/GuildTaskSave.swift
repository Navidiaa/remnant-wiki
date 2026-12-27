import Foundation

enum GuildTaskSave {
    struct Progress: Sendable {
        var inProgress: Set<String> = []
        var locked: Set<String> = []
        var claimed: Set<String> = []
        var killCounts: [Int] = []
        var objectives: [String: Objective] = [:]
        var recruitedCharacters: Set<Int> = []
        var charactersByCareer: [Int: [Int]] = [:]
        var battleRank: Int?

        func kills(for counter: Int) -> Int? {
            killCounts.indices.contains(counter) ? killCounts[counter] : nil
        }
    }

    struct Objective: Sendable {
        let current: Int
        let required: Int
        var remaining: Int { max(0, required - current) }
    }

    struct HuntRule {
        let counter, quantity: Int
    }

    private struct Rules: Decodable {
        let classCategories: [Int]
        let tasks: [Task]
    }

    private struct Task: Decodable {
        let id: String
        let row: Int
        let storyMin: Int
        let storyMax: Int
        let prerequisite: UInt32?
        let goal: Goal
    }

    private struct Goal: Decodable {
        enum Kind: Int, Decodable {
            case monsters = 1, items, members, chain, chests, weapons
        }

        let type: Kind
        let quantity: Int
        let target: Int?
        let stat: Int?
        let value: Int?
    }

    private struct Member {
        let category: Int?
        let strength: Int
        let intellect: Int
        let speed: Int

        func meets(_ goal: Goal) -> Bool {
            guard goal.target == -1 || goal.target == category else { return false }
            switch goal.stat {
            case 0: return true
            case 2: return strength >= (goal.value ?? 0)
            case 3: return intellect >= (goal.value ?? 0)
            case 4: return speed >= (goal.value ?? 0)
            default: return false
            }
        }
    }

    private static let rules: Rules? = {
        guard let url = Bundle.main.url(forResource: "GuildTaskRules", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Rules.self, from: data)
    }()

    static let hunts: [String: HuntRule] = Dictionary(uniqueKeysWithValues: (rules?.tasks ?? []).compactMap { task in
        guard task.goal.type == .monsters, let counter = task.goal.target, task.goal.quantity > 0 else { return nil }
        return (task.id, HuntRule(counter: counter, quantity: task.goal.quantity))
    })

    static let requiredCareers: [String: Int] = Dictionary(uniqueKeysWithValues: (rules?.tasks ?? []).compactMap { task in
        guard task.goal.type == .members, task.goal.stat == 0,
              let category = task.goal.target, category >= 0 else { return nil }
        return (task.id, category)
    })

    static func read(bytes: [UInt8], story: Int?, bag: [UInt32: Int]?, unitTable: Int, unitStride: Int, heldOffset: Int,
                     u16: (Int) -> UInt16, u32: (Int) -> UInt32) -> Progress? {
        guard let rules, let story, let bag else { return nil }
        // SAVE v1 packs E2 (commission records), E5 (kill counts),
        // EA (system counters), ED (unions), F2 (equipped weapons), and F5 (units).
        let taskTable = 0x20f94
        let kills = 0x212d8
        let system = 0x299d8
        let unions = 0x29c6c
        let unitWeapons = 0x29f0c
        guard (0..<201).allSatisfy({ Int(u16(taskTable + $0 * 4)) == $0 }),
              (0..<424).allSatisfy({ Int(u16(kills + $0 * 4)) == $0 }) else { return nil }

        var totalItems = bag
        var weapons: [UInt32: [Int]] = [:]
        var members: [Member] = []
        var recruitedCharacters: Set<Int> = []
        var charactersByCareer: [Int: [Int]] = [:]

        func recordWeapon(at row: Int) {
            let id = u32(row)
            guard id >> 16 == 0x7f else { return }
            weapons[id, default: []].append(Int(Int16(bitPattern: u16(row + 9))))
        }

        for index in 0..<100 { recordWeapon(at: 0x21b0c + 120 * index) }
        for index in 0..<404 {
            let row = unitTable + index * unitStride
            guard bytes[row + 1] == 1 else { continue }
            let character = Int(u16(row + 4))
            recruitedCharacters.insert(character)
            for slot in 0..<8 {
                let held = row + heldOffset + slot * 5
                totalItems[u32(held), default: 0] += Int(Int8(bitPattern: bytes[held + 4]))
            }
            for offset in [127, 129] {
                let equipment = Int(u16(row + offset))
                if equipment < 808 { recordWeapon(at: unitWeapons + 120 * equipment) }
            }
            let union = Int(bytes[row + 8])
            if union < 8, bytes[unions + union * 84 + 1] == 1 { continue }
            let career = Int(u16(row + 9))
            let category = rules.classCategories.indices.contains(career) ? rules.classCategories[career] : nil
            if let category { charactersByCareer[category, default: []].append(character) }
            members.append(Member(category: category, strength: Int(bytes[row + 47]),
                                  intellect: Int(bytes[row + 55]), speed: Int(bytes[row + 63])))
        }

        // The guild desk computes objective completion when it builds the list (main+0x2706890).
        let killCounts = (0..<424).map { Int(u16(kills + $0 * 4 + 2)) }
        func objectiveProgress(_ goal: Goal) -> Int {
            let target = goal.target ?? -1
            switch goal.type {
            case .monsters: return killCounts.indices.contains(target) ? killCounts[target] : 0
            case .items: return target >= 0 ? totalItems[UInt32(target), default: 0] : 0
            case .members: return members.count { $0.meets(goal) }
            case .chain: return Int(Int16(bitPattern: u16(system + 23)))
            case .chests: return Int(u16(system + 31))
            case .weapons:
                return target >= 0 ? weapons[UInt32(target), default: []].count { $0 >= (goal.value ?? 0) } : 0
            }
        }

        // The five count bytes precede the packed EA battle-rank field.
        var progress = Progress(killCounts: killCounts, recruitedCharacters: recruitedCharacters,
                                charactersByCareer: charactersByCareer, battleRank: Int(u16(system + 5)))
        for task in rules.tasks {
            guard (0..<201).contains(task.row) else { continue }
            let record = taskTable + task.row * 4
            let claimed = bytes[record + 3] != 0
            let required = task.goal.quantity
            let current = claimed ? required : max(0, min(required, objectiveProgress(task.goal)))
            progress.objectives[task.id] = Objective(current: current, required: required)
            guard !claimed else { progress.claimed.insert(task.id); continue }
            // Listed commissions remain visible at the desk even after their initial gate changes.
            let unlocked = story >= task.storyMin && (task.storyMax == 0 || story <= task.storyMax)
                && (task.prerequisite.map { bag[$0, default: 0] > 0 } ?? true)
            if bytes[record + 2] == 0 && !unlocked {
                progress.locked.insert(task.id)
            } else if current < required {
                progress.inProgress.insert(task.id)
            }
        }
        return progress
    }
}
