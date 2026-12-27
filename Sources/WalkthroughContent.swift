import Foundation

struct WalkthroughContent: Decodable {
    struct Chapter: Decodable, Identifiable {
        let id, title: String
        let stageIds: [String]
    }

    struct Stage: Decodable, Identifiable {
        struct Reference: Decodable {
            enum Kind: String, Decodable { case card, quest }
            let type: Kind
            let id: String
        }

        struct Paragraph: Identifiable {
            let id: String
            let card: Card?
            var questIDs: [String] = []
        }

        let id, title: String
        let entryRefs: [Reference]

        func paragraphs(cards: [String: Card]) -> [Paragraph] {
            var result: [Paragraph] = []
            for reference in entryRefs {
                switch reference.type {
                case .card:
                    if let card = cards[reference.id] {
                        result.append(Paragraph(id: card.id, card: card))
                    }
                case .quest:
                    if result.isEmpty {
                        result.append(Paragraph(id: id + ":opening", card: nil))
                    }
                    result[result.count - 1].questIDs.append(reference.id)
                }
            }
            return result
        }
    }

    struct Step: Decodable, Identifiable {
        let id, text: String
        let order: Int
    }

    struct Card: Decodable, Identifiable {
        let id, title, summary: String
        let steps: [Step]
        let notes, assetIds, relatedQuestIds: [String]
    }

    struct Quest: Decodable, Identifiable {
        struct Acceptance: Decodable {
            let city, place, npc: String?
        }

        struct Timing: Decodable {
            let kind, text: String
        }

        struct Availability: Decodable {
            let minimumStory, beforeStory: Int?
            let requiredMaps: [String]?
            let recruitedAny: [Int]?
        }

        struct Sequence: Decodable {
            let title: String
            let entries: [String]
        }

        struct Item: Decodable {
            let name: String
            let quantity: Int?

            var display: String { quantity.map { "\(name) ×\($0)" } ?? name }
        }

        struct AdditionalReward: Decodable {
            let condition: String
            let gold: Int?
            let items: [Item]
        }

        struct Cost: Decodable {
            let item: String
            let gold: Int
        }

        let id, title: String
        let number: Int
        let acceptance: Acceptance
        let availability: Availability?
        let conditions, routeSequence, unlocks, notes, assetIds, dependencyIds: [String]
        let steps: [Step]
        let timingNotes: [Timing]
        let decisionSequences: [Sequence]
        let rewardsSummary: String
        let goldReward: Int?
        let itemRewards: [Item]
        let additionalRewards: [AdditionalReward]
        let costs: [Cost]
    }

    struct Asset: Decodable, Identifiable {
        let id, title, path, availability: String
        let defaultVisible: Bool

        var bundledURL: URL? {
            guard availability == "available", defaultVisible else { return nil }
            let file = path as NSString
            return Bundle.main.url(forResource: (file.lastPathComponent as NSString).deletingPathExtension,
                                   withExtension: file.pathExtension,
                                   subdirectory: "Walkthrough/" + file.deletingLastPathComponent)
        }
    }

    let schemaVersion: String
    let chapters: [Chapter]
    let stages: [Stage]
    let cards: [Card]
    let quests: [Quest]
    let assets: [Asset]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "guide", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let guide = try? decoder.decode(Self.self, from: data), guide.schemaVersion == "1.0.0" else { return nil }
        return guide
    }()

    static let rewardQuestsByItem: [String: [Quest]] = {
        var matches: [String: [Quest]] = [:]
        for quest in (bundled?.quests ?? []).sorted(by: { $0.number < $1.number }) {
            let names = Set((quest.itemRewards + quest.additionalRewards.flatMap(\.items)).map(\.name))
            for name in names {
                matches[name, default: []].append(quest)
            }
        }
        return matches
    }()
}

struct WalkthroughMapLinks {
    struct Target: Hashable {
        let regionID: String
        let mapID: String?
    }

    static let scheme = "tlr-guide-map"
    private let targets: [String: Set<Target>]
    private let pattern: NSRegularExpression?
    private let validIDs: Set<String>
    private let soleSubmapIDs: [String: String]

    init(regions: [(id: String, names: [String], maps: [RegionMap])]) {
        var names: [String: Set<Target>] = [:]
        for region in regions {
            for name in region.names where name.count >= 2 {
                names[name, default: []].insert(Target(regionID: region.id, mapID: nil))
            }
            for map in region.maps {
                let target = Target(regionID: region.id, mapID: map.id)
                for name in [map.name, map.alias] where name.count >= 2 {
                    names[name, default: []].insert(target)
                    for parent in region.names where !parent.isEmpty {
                        for separator in ["-", "－", "—", "–", "·", " · ", " - ", "的", "：", ":"] {
                            names[parent + separator + name, default: []].insert(target)
                        }
                    }
                }
            }
        }
        targets = names
        validIDs = Set(regions.flatMap { [$0.id] + $0.maps.map(\.id) })
        soleSubmapIDs = regions.reduce(into: [:]) { ids, region in
            if region.maps.count == 1 { ids[region.id] = region.maps[0].id }
        }
        let alternatives = names.keys.sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:))
        pattern = alternatives.isEmpty ? nil : try? NSRegularExpression(pattern: alternatives.joined(separator: "|"))
    }

    func route(for url: URL) -> Route? {
        guard url.scheme == Self.scheme else { return nil }
        let id = String(url.absoluteString.dropFirst(Self.scheme.count + 1))
        guard validIDs.contains(id) else { return nil }
        return Route(id: soleSubmapIDs[id] ?? id)
    }

    func text(_ text: String) -> AttributedString {
        let source = text as NSString
        guard let pattern else { return AttributedString(text) }
        let matches = pattern.matches(in: text, range: NSRange(location: 0, length: source.length))
        let regions = Set(matches.compactMap { match -> String? in
            guard let candidates = targets[source.substring(with: match.range)] else { return nil }
            let parentIDs = Set(candidates.map(\.regionID))
            return parentIDs.count == 1 ? parentIDs.first : nil
        })
        var result = AttributedString()
        var offset = 0
        for match in matches {
            let range = match.range
            result += AttributedString(source.substring(with: NSRange(location: offset, length: range.location - offset)))
            let name = source.substring(with: range)
            var run = AttributedString(name)
            if let candidates = targets[name], let id = destination(candidates, context: regions) {
                run.link = URL(string: Self.scheme + ":" + id)
            }
            result += run
            offset = NSMaxRange(range)
        }
        result += AttributedString(source.substring(from: offset))
        return result
    }

    private func destination(_ candidates: Set<Target>, context: Set<String>) -> String? {
        if candidates.count == 1, let target = candidates.first { return target.mapID ?? target.regionID }
        let literalRegions = candidates.filter { $0.mapID == nil }
        if literalRegions.count == 1 { return literalRegions.first?.regionID }
        let contextual = candidates.filter { context.contains($0.regionID) }
        let eligible = contextual.isEmpty ? candidates : contextual
        if eligible.count == 1, let target = eligible.first { return target.mapID ?? target.regionID }
        let parents = Set(eligible.map(\.regionID))
        return parents.count == 1 ? parents.first : nil
    }
}


/// Only references to a known local quest get a link. Explicit numbers distinguish same-title quests.
enum QuestReferences {
    private static let quests = WalkthroughContent.bundled?.quests ?? []
    private static let numbers = Dictionary(uniqueKeysWithValues: quests.map { ($0.number, $0) })
    private static let names = Dictionary(grouping: quests, by: { key($0.title) })
    private static let aliases = ["彩虹的羁绊": "羁绊", "星海巫女": "星海的巫女"]
    private static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.lowercased().filter { !$0.isWhitespace }
    }

    private static let pattern: NSRegularExpression? = {
        let titles = (quests.map(\.title) + Array(aliases.keys)).sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let quoted = #"[「『【《“\"]([^」』】》”\"\n]{1,45})[」』】》”\"]"#
        let numbered = #"(?<!公会)(?<!工会)(?:支线(?:任务)?|任务)\s*(?:第\s*)?([0-9]{1,3})(?![0-9])\s*(?:号)?(?:\s*"# + quoted + ")?"
        return try? NSRegularExpression(pattern: numbered + "|" + quoted + "|(?:完成|接取|支线任务|支线)\\s*(" + titles + ")")
    }()

    static func id(for url: URL) -> String? {
        guard url.scheme == "tlr-quest", let id = url.host, quests.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    static func text(_ value: String, plain: (String) -> AttributedString = { AttributedString($0) }) -> AttributedString {
        guard let pattern else { return plain(value) }
        let source = value as NSString
        var result = AttributedString()
        var offset = 0
        for match in pattern.matches(in: value, range: NSRange(location: 0, length: source.length)) {
            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : source.substring(with: range)
            }
            let name = group(2) ?? group(3) ?? group(4)
            let matches = name.map { names[key(aliases[$0] ?? $0)] ?? [] } ?? []
            let quest: WalkthroughContent.Quest?
            if let number = group(1).flatMap(Int.init), let numbered = numbers[number] {
                quest = name == nil || matches.contains(where: { $0.id == numbered.id }) ? numbered : nil
            } else { quest = matches.count == 1 ? matches.first : nil }
            guard let quest else { continue }
            let range = match.range
            result += plain(source.substring(with: NSRange(location: offset, length: range.location - offset)))
            var reference = AttributedString(source.substring(with: range))
            reference.link = URL(string: "tlr-quest://" + quest.id)
            result += reference
            offset = NSMaxRange(range)
        }
        if offset == 0 { return plain(value) }
        result += plain(source.substring(from: offset))
        return result
    }
}
