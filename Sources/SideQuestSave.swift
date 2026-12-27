import Foundation

enum SideQuestSave {
    struct Progress: Sendable {
        var completed: Set<Int> = []
        var current: Set<Int> = []
        var missed: Set<Int> = []
        var locked: Set<Int> = []
        var mapLocked: Set<Int> = []
    }

    private enum Status: Int {
        case current = 1, completed = 2, missed = 3
    }

    private struct Quest: Decodable {
        let number: Int
        let rules: [Rule]
    }

    private struct Rule: Decodable {
        let variable: Int
        let conditionVariable: Int
        let conditionValue: Int
        let gateVariable: Int
        let gateValue: Int
        let stages: [[Int]]

        func activeStage(value: (Int) -> Int) -> (threshold: Int, status: Status)? {
            if conditionVariable != 0, value(conditionVariable) != conditionValue { return nil }
            if gateVariable != 0, value(gateVariable) != gateValue { return nil }
            let current = value(variable)
            guard let stage = stages.last(where: { $0.count == 2 && current >= $0[0] }),
                  let status = Status(rawValue: stage[1]) else { return nil }
            return (stage[0], status)
        }
    }

    private static let quests: [Quest]? = {
        guard let url = Bundle.main.url(forResource: "quest-completion", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Quest].self, from: data)
    }()

    static func read(progress saveProgress: MaterialSaveProgress, recruited: Set<Int>,
                     u32: (Int) -> UInt32) -> Progress? {
        guard let quests else { return nil }
        // SAVE v1 deserializer main+0x28717a0 copies Int03 and Bool03 from these packed offsets.
        func value(_ field: Int) -> Int {
            let index = field % 1_000
            if field >= 100_000 {
                return Int((u32(0xd274 + 4 * (index / 4)) >> (index % 4)) & 1)
            }
            return Int(Int32(bitPattern: u32(0x9b74 + 4 * index)))
        }
        var progress = Progress()
        var assistantStage = 0
        for quest in quests {
            let stages = quest.rules.compactMap { $0.activeStage(value: value) }
            if stages.contains(where: { $0.status == .completed }) {
                progress.completed.insert(quest.number)
            } else if stages.contains(where: { $0.status == .current && isCurrentPhase(quest.number, threshold: $0.threshold) }) {
                progress.current.insert(quest.number)
            } else if stages.contains(where: { $0.status == .missed }) {
                progress.missed.insert(quest.number)
            }
            if quest.number == 52, let variable = quest.rules.first?.variable {
                assistantStage = value(variable)
            }
        }

        if let catalog = WalkthroughContent.bundled {
            let numbers = Dictionary(uniqueKeysWithValues: catalog.quests.map { ($0.id, $0.number) })
            for quest in catalog.quests where !progress.completed.contains(quest.number)
                && !progress.current.contains(quest.number) && !progress.missed.contains(quest.number) {
                let gate = quest.availability
                if let before = gate?.beforeStory, let story = saveProgress.story, story >= before {
                    progress.missed.insert(quest.number)
                    continue
                }
                // The two guides disagree about the required preceding quest for no. 20.
                let required = quest.number == 20 ? [] : quest.dependencyIds.compactMap { numbers[$0] }
                let storyLocked = gate?.minimumStory.flatMap { minimum in
                    saveProgress.story.map { $0 < minimum }
                } ?? false
                let needsRecruit = gate?.recruitedAny.map { recruited.isDisjoint(with: $0) } ?? false
                let earlierAssistantPhase = (quest.number == 53 && assistantStage < 3_000)
                    || (quest.number == 54 && assistantStage < 4_000)
                if storyLocked || needsRecruit || earlierAssistantPhase
                    || required.contains(where: { !progress.completed.contains($0) })
                    || (quest.number == 70 && !progress.current.isEmpty) {
                    progress.locked.insert(quest.number)
                }
                let requiredMaps = (gate?.requiredMaps ?? []) + [quest.acceptance.city.flatMap { cityMaps[$0] }].compactMap { $0 }
                if requiredMaps.contains(where: saveProgress.maps.isLocked) {
                    progress.mapLocked.insert(quest.number)
                }
            }
        }
        return progress
    }

    private static let cityMaps = [
        "阿斯拉姆": "ASC", "塞拉帕雷斯": "CPC", "圣都艾利西昂": "ERC",
        "巴特罗萨": "VAL", "戈尔": "GOL", "梅尔菲娜": "MEL",
        "巴鲁克": "BAR", "罗约蒂亚": "RIO", "罗约地亚": "RIO",
        "龙城纳迦": "NGP", "帝都文登巴尔特": "UNB"
    ]

    private static func isCurrentPhase(_ number: Int, threshold: Int) -> Bool {
        // QE0820 is one journal entry covering three numbered guide phases.
        switch number {
        case 52: return threshold < 3_000
        case 53: return (3_000..<4_000).contains(threshold)
        case 54: return threshold >= 4_000
        default: return true
        }
    }
}
