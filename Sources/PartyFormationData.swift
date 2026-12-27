import Foundation

struct PartySquad: Codable, Equatable, Sendable {
    var slots: [Int?]
    var formation: Int

    static func read(_ bytes: [UInt8]) -> [Self] {
        (0..<5).map { squad in
            let start = 0x29c78 + squad * 84
            func word(_ offset: Int) -> Int { Int(bytes[offset]) + Int(bytes[offset + 1]) * 256 }
            return Self(slots: (0..<5).map { slot in
                let index = word(start + 2 * slot)
                return index == 65535 ? nil : index
            }, formation: word(start - 4))
        }
    }
}

struct PartyRules: Decodable, Sendable {
    enum Focus: String, CaseIterable, Sendable {
        case balanced = "均衡"
        case physical = "武技"
        case mystic = "术法"
        case defense = "防御"
        case speed = "速度"

        private var stats: [Int] {
            switch self {
            case .balanced: []
            case .physical: [0, 4]
            case .mystic: [2, 5]
            case .defense: [1, 3]
            case .speed: [6]
            }
        }

        static func matching(_ rates: [[Int]]) -> Set<Self> {
            let emphasis = allCases.filter { $0 != .balanced }.map { focus in
                // Use the strongest relevant boost at each position so related stats are counted once.
                (focus, rates.reduce(0) { score, row in
                    score + (focus.stats.map { max(0, row[$0] - 100) }.max() ?? 0)
                })
            }
            let strongest = emphasis.map { $0.1 }.max() ?? 0
            var result = Set(emphasis.filter { $0.1 > 0 && $0.1 * 3 >= strongest * 2 }.map { $0.0 })
            if rates.allSatisfy({ $0.allSatisfy { (90...115).contains($0) } }) {
                result.insert(.balanced)
            }
            return result
        }
    }

    struct Tier: Decodable, Identifiable, Sendable {
        let id, family, level: Int
        let scroll: UInt32
        let name: String
        let needs, positions: [Int]
        let rates: [[Int]]
    }

    let tiers: [Tier]
    let traits: [Int: [Int]]
    static let game = Bundle.main.url(forResource: "party-formations", withExtension: "json", subdirectory: "Walkthrough")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    static let stats = ["物攻", "物防", "术攻", "术防", "力量", "智力", "速度"]
    static let traitNames = ["特殊队员", "非特殊队员", "七人众", "男性", "女性",
                             "人类", "鱼人", "青蛙族", "猫族", "物理型", "术法型", "速度型", "回复型"]

    func tier(_ id: Int) -> Tier? { tiers.first { $0.id == id } }

    func totals(for characters: [Int]) -> [Int]? {
        var totals = Array(repeating: 0, count: Self.traitNames.count)
        for character in characters {
            guard let flags = traits[character], flags.count == totals.count else { return nil }
            for i in totals.indices { totals[i] += flags[i] }
        }
        return totals
    }

    func strongest(family: Int, characters: [Int], owned: Set<UInt32>) -> Tier? {
        guard let totals = totals(for: characters) else { return nil }
        return tiers.filter { entry in
            entry.family == family && owned.contains(entry.scroll) && zip(totals, entry.needs).allSatisfy { $0 >= $1 }
        }.max { $0.level < $1.level }
    }
}


struct PartyWriteRequest: Codable, Sendable {
    var id = UUID()
    let source: Int
    let fingerprint: Data
    let squads: [PartySquad]
    var target: Int?
    var overwriteSource: Bool?
    func withTarget(_ slot: Int) -> Self { var copy = self; copy.target = slot; return copy }
}

struct PartyWriteReply: Codable {
    let slot: Int?
    let message: String
}
