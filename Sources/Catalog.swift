import Foundation

let book = Library.shared

enum EquipmentSpecialEffects {
    static let filter = "特殊效果"

    static var additional: [String: [String]] { indexed.additional }
    static var hidden: [String: [String]] { indexed.hidden }

    private static let indexed: (additional: [String: [String]], hidden: [String: [String]]) = {
        let native = Dictionary(grouping: book.query("""
            select g.a, effect.name from edge g
            join entry item on item.id=g.a and item.kind='物品'
            join entry effect on effect.id=g.b
            where g.label='特殊效果' and exists (
                select 1 from json_each(item.fields)
                where value->>0='种类' and value->>1 in ('剑','刀','斧','锤','枪','杖','盾')
            )
            order by g.a,effect.name
            """), by: { $0[0] }).mapValues { $0.map { $0[1] } }
        var nativeHidden: [String: [String]] = [:]
        if let url = Bundle.main.url(forResource: "equipment-hidden-effects", withExtension: "json", subdirectory: "Walkthrough"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            nativeHidden = decoded
        }
        var additional = native
        var hidden = nativeHidden
        let guide = book.query("""
            select item.id,coalesce(mirror.b,''),coalesce(field.value->>1,'')
            from entry item
            left join edge mirror on mirror.a=item.id and mirror.label='重制版同形态资料'
            left join json_each(item.fields) field on field.value->>0='附加效果'
            where item.kind in ('武器','盾牌')
            order by item.id,mirror.b
            """)
        for row in guide {
            if let known = native[row[1]] {
                additional[row[0]] = known
            } else if additional[row[0]] == nil, !["", "无", "无额外效果", "稀有品标记"].contains(row[2]) {
                additional[row[0]] = [row[2]]
            }
            if let bonuses = nativeHidden[row[1]] { hidden[row[0]] = bonuses }
        }
        return (additional, hidden)
    }()

    static func markedName(_ name: String, id: String?) -> String {
        guard let id, hidden[id] != nil else { return name }
        return name + "*"
    }
}

extension Entry {
    enum WeaponArtDirection: String, Decodable {
        case power, speed, both

        var title: String {
            switch self {
            case .power: "力量型"
            case .speed: "速度型"
            case .both: "力量型 / 速度型"
            }
        }

        static let byWeapon: [String: Self] = {
            guard let url = Bundle.main.url(forResource: "weapon-art-directions", withExtension: "json",
                                            subdirectory: "Walkthrough"),
                  let data = try? Data(contentsOf: url) else { return [:] }
            return (try? JSONDecoder().decode([String: Self].self, from: data)) ?? [:]
        }()
    }

    var weaponArtDirection: WeaponArtDirection? {
        if let direction = WeaponArtDirection.byWeapon[id] { return direction }
        switch value("武技派生") {
        case "力量型": return .power
        case "速度型": return .speed
        default: return nil
        }
    }
}

struct AccessoryRequests: Decodable {
    struct Member: Sendable {
        let unitID: Int
        let name: String
        let battlePC: Int
        let focus: Int
        let equipped: [Int]
    }

    struct Candidate: Identifiable {
        let name: String
        let specified: Bool
        var id: String { name }
    }

    private struct Rule: Decodable {
        let rank: Int
        let specialOnly: Bool
        let traits: Int
    }

    private let accessories: [Int: Rule]
    private let units: [Int: [[Int]]]

    private static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "accessory-requests", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    private static func specifiedNames(_ guide: Entry) -> Set<String> {
        let gameNames = ["依莉娜": "伊莉娜", "薇奥莱特": "维奥莱特"]
        let notes = guide.value("限制与资料分歧")
        return Set(notes.components(separatedBy: "指定索取者：").dropFirst().flatMap { record in
            let names = record.prefix { !"。；，\n".contains($0) }
            return names.split(separator: "、").map { rawName in
                let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                return gameNames[name] ?? name
            }.filter { !$0.isEmpty }
        })
    }

    struct Request: Identifiable {
        let item: UInt32
        let name: String
        let specified: Bool
        let stored: Int
        let rank: Int
        let effects: String
        var id: String { "item:\(item)" }
    }

    private static let specifiedByItem: [String: Set<String>] = {
        var result: [String: Set<String>] = [:]
        for row in book.query("select \(book.columns) from entry e where e.kind='饰品' and e.fields like '%指定索取者：%'") {
            let guide = book.decode(row)
            if let id = Catalog.accessoryGameID(guide.id) { result[id] = specifiedNames(guide) }
        }
        return result
    }()

    private static let itemNames: [Int: String] = {
        guard let rules = bundled else { return [:] }
        let ids = Set(rules.accessories.keys.map { "item:\($0)" })
        let names = TeammateMaterialNeed.itemNames(for: ids)
        return rules.accessories.keys.reduce(into: [:]) { result, item in
            result[item] = names["item:\(item)"]
        }
    }()

    private static let effectsByItem: [Int: String] = {
        guard let rules = bundled else { return [:] }
        let guideEffects = book.query("""
            select e.id, effect.value->>1 from entry e
            join json_each(e.fields) effect on effect.value->>0='附加效果'
            where e.kind='饰品'
            """)
        var additional: [String: String] = [:]
        for row in guideEffects {
            guard let id = Catalog.accessoryGameID(row[0]),
                  !["", "无", "无额外效果"].contains(row[1]) else { continue }
            additional[id] = row[1]
        }
        let native = Dictionary(grouping: book.query("""
            select g.a, effect.name from edge g
            join entry effect on effect.id=g.b
            where g.label='特殊效果' and g.a like 'item:%'
            order by g.a, effect.name
            """), by: { $0[0] }).mapValues { $0.map { $0[1] } }

        return rules.accessories.keys.reduce(into: [:]) { result, item in
            let id = "item:\(item)"
            let stats = (Catalog.accessoryStats[id] ?? []).map { "\($0.title) \($0.value)" }
            let effects = additional[id].map { [$0] } ?? native[id] ?? []
            result[item] = (stats + effects).joined(separator: " · ")
        }
    }()

    static func requests(unitID: Int, progress: MaterialSaveProgress) -> [Request]? {
        guard let rules = bundled,
              let member = progress.accessoryRequestMembers.first(where: { $0.unitID == unitID }) else { return nil }
        return rules.accessories.compactMap { item, rule -> Request? in
            let key = UInt32(item)
            guard !member.equipped.contains(item), let name = itemNames[item] else { return nil }
            let specified = specifiedByItem["item:\(item)"]?.contains(member.name) == true
            guard specified || rules.couldRequest(item, member: member) else { return nil }
            return Request(item: key, name: name, specified: specified, stored: progress.ownedEquipment[key]?.stored ?? 0,
                           rank: rule.rank, effects: effectsByItem[item] ?? "")
        }.sorted { a, b in
            if a.specified != b.specified { return a.specified }
            return a.item < b.item
        }
    }

    static func candidates(for item: String?, guide: Entry, members: [Member]) -> [Candidate] {
        let specified = specifiedNames(guide)
        let itemID = item.flatMap { Int($0.dropFirst("item:".count)) }
        let possible = Set(members.compactMap { member -> String? in
            guard let itemID, bundled?.couldRequest(itemID, member: member) == true else { return nil }
            return member.name
        })
        return specified.sorted().map { Candidate(name: $0, specified: true) }
            + possible.subtracting(specified).sorted().map { Candidate(name: $0, specified: false) }
    }

    private func couldRequest(_ item: Int, member: Member) -> Bool {
        guard let rule = accessories[item], !rule.specialOnly, rule.rank > 0,
              !member.equipped.contains(item), let focuses = units[member.battlePC],
              focuses.indices.contains(member.focus - 1) else { return false }
        return zip(focuses[member.focus - 1], member.equipped).contains { traits, current in
            let currentRank = accessories[current]?.rank ?? 0
            return traits & rule.traits != 0 && rule.rank > currentRank
        }
    }
}

enum Module: String, CaseIterable, Identifiable {
    case monster = "怪物", material = "素材", weapon = "武器", weaponTree = "武器派生", accessory = "饰品", map = "地图"
    case monsterDissection = "怪物分解", shop = "商店"
    case myEquipment = "我的装备"
    case guildTask = "公会任务", formation = "阵型", arcana = "禁咒", blueArt = "青天技", character = "人物", career = "职业"
    var id: Self { self }
    var icon: String {
        switch self {
        case .monster: "pawprint"
        case .monsterDissection: "scissors"
        case .material: "diamond"
        case .weapon: "hammer"
        case .weaponTree: "point.3.connected.trianglepath.dotted"
        case .accessory: "rosette"
        case .map: "map"
        case .shop: "storefront"
        case .myEquipment: "shield.lefthalf.filled"
        case .guildTask: "scroll"
        case .formation: "square.grid.3x3"
        case .arcana: "sparkles"
        case .blueArt: "bolt.fill"
        case .character: "person.2"
        case .career: "person.badge.shield.checkmark"
        }
    }
    var placeholder: String {
        switch self {
        case .monster: "搜索怪物、地点或素材"
        case .monsterDissection: "搜索捕获物、来源怪物或分解素材"
        case .material: "搜索素材、怪物或地图"
        case .weapon: "搜索武器或盾牌"
        case .weaponTree: "搜索初始武器或盾牌"
        case .accessory: "搜索饰品"
        case .map: "搜索地区或子地图"
        case .shop: "搜索店铺、城市或商品"
        case .myEquipment: "搜索持有装备"
        case .guildTask: "搜索任务、目标或奖励"
        case .formation: "搜索阵型或进化名称"
        case .arcana: "搜索禁咒或起手法术"
        case .blueArt: "搜索技能、人物或武器"
        case .character: "搜索人物"
        case .career: "搜索职业"
        }
    }
    static func forEntry(_ entry: Entry) -> Self? {
        if entry.kind == "怪物" { return .monster }
        if entry.kind == "商店" { return .shop }
        if entry.kind == "子地图" || entry.kind == "地区" { return .map }
        if entry.kind == "公会任务" { return .guildTask }
        if entry.kind == "阵型" { return .formation }
        if entry.kind == "禁咒" { return .arcana }
        if entry.kind == "青天技" { return .blueArt }
        if entry.kind == "人物" { return .character }
        if entry.kind == "常规职业" || entry.kind == "固定职业" { return .career }
        if entry.equipmentFamily == "武器" || (entry.kind == "物品" && entry.equipmentFamily == "盾牌") { return .weapon }
        if entry.equipmentFamily == "饰品" { return .accessory }
        if entry.kind == "物品", entry.value("分类") == "捕获物" { return .monsterDissection }
        if entry.kind == "物品" { return .material }
        return nil
    }
}

struct Route: Hashable {
    var id: String
    var point = ""
    var weaponTree = false
}

struct MapLocation: Identifiable {
    let map, place: String
    let markers: [String]
    var id: String { map }

    init(map: String, place: String, markers: [String]) {
        self.map = map
        self.place = place
        var seen = Set<String>()
        self.markers = markers.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

struct RegionMap: Identifiable {
    let id, name, alias: String
}

struct WikiMapIndex: Sendable {
    struct Submap: Sendable {
        let code, name, region, alias: String
        let image: URL?
        let hasSheet: Bool
    }

    static let shared = Self()
    let submaps: [Submap]
    private let canonicalCodes: [String: String]
    private let groupedCodes: [String: [String]]
    private let markerMaps: [String: [String]]

    private init() {
        let rows = book.query("""
            select distinct substr(e.id,5),e.name,coalesce(s.area,a.name,scene.name,''),e.alias,s.image
            from entry e left join map_sheet s on 'map:'||s.code=e.id
            left join edge g on g.a=e.id and g.label='所属地区'
            left join entry a on a.id=g.b
            left join entry scene on scene.id='area:'||upper(substr(e.id,5,3))
            where e.id glob 'map:*'
            order by 1
            """)
        let maps = rows.map { row in
            Submap(code: row[0], name: row[1], region: row[2], alias: row[3],
                   image: row[4].isEmpty ? nil : Bundle.main.url(forResource: row[4], withExtension: nil, subdirectory: "maps"),
                   hasSheet: !row[4].isEmpty)
        }
        let exactCodes = Dictionary(grouping: maps, by: { $0.code.uppercased() })
        var canonical: [String: String] = [:]
        var codes: [String: [String]] = [:]
        // A shared name identifies candidates; matching rasters confirm that their coordinates share a map.
        let byPlace = Dictionary(grouping: exactCodes.values.compactMap { $0.first(where: { $0.image != nil }) ?? $0.first },
                                 by: { [$0.region, $0.name] })
        for group in byPlace.values {
            var byRaster: [Data: String] = [:]
            for map in group.sorted(by: { $0.code < $1.code }) {
                let raster = group.count > 1 && !map.region.isEmpty
                    ? map.image.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) } : nil
                let primary = raster.flatMap { byRaster[$0] } ?? map.code
                if let raster { byRaster[raster] = primary }
                canonical[map.code.uppercased()] = primary
                codes[primary, default: []].append(contentsOf: exactCodes[map.code.uppercased(), default: []].map(\.code))
            }
        }
        canonicalCodes = canonical
        groupedCodes = codes
        submaps = maps.filter { canonical[$0.code.uppercased()] == $0.code }
        markerMaps = Dictionary(grouping: book.query("select marker,map from marker"), by: { $0[0] })
            .mapValues { $0.map { $0[1] } }
    }

    func canonical(_ code: String) -> String { canonicalCodes[code.uppercased()] ?? code }
    func codes(for code: String) -> [String] { groupedCodes[canonical(code)] ?? [code] }
    func codes(for code: String, marker: String) -> [String] {
        let candidates = codes(for: code)
        let matching = markerMaps[marker, default: []].filter { candidates.contains($0) }
        return matching.isEmpty ? [code] : matching
    }

    func idsJSON(for code: String) -> String {
        String(decoding: (try? JSONEncoder().encode(codes(for: code))) ?? Data(), as: UTF8.self)
    }
}

struct MonsterMarks: OptionSet {
    let rawValue: UInt8

    static let onceOnly = Self(rawValue: 1 << 0)
    static let purpleDrop = Self(rawValue: 1 << 1)
    static let goldDrop = Self(rawValue: 1 << 2)
}

struct MapSourceRow: Identifiable {
    let id, name: String
    let route: Route
    let markers: Set<String>
    let isRare: Bool
    let marks: MonsterMarks
    var isMonster: Bool { route.id.hasPrefix("monster:") }
}

struct MapSources {
    let materials, monsters: [MapSourceRow]
    let chests: [MapChest]
}

struct MapChest: Identifiable {
    struct Reward {
        let id, name, amount: String
    }

    let id, number: String
    let rewards: [Reward]
}

struct MonsterStrength: Decodable, Comparable {
    let level: Int?
    let hp: Int?

    static let unknown = Self(level: nil, hp: nil)

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.level ?? Int.max, lhs.hp ?? Int.max) < (rhs.level ?? Int.max, rhs.hp ?? Int.max)
    }

    var badge: String? {
        if let level { return "Lv. \(level)" }
        return hp.map { "基础 HP \($0.formatted())" }
    }

    var summary: String? {
        guard let badge else { return nil }
        if level != nil, let hp { return combined(badge, "基础 HP \(hp.formatted())") }
        return badge
    }
}

struct MonsterConfiguration: Identifiable {
    let ids: [String]
    let locations: [MapLocation]
    let strength: MonsterStrength
    let rareLabel: String?
    let marks: MonsterMarks
    var id: String { ids[0] }
    var places: [String] { Set(locations.map(\.place)).sorted() }

    var label: String {
        let numbers = ids.prefix(3).map { String($0.dropFirst("monster:".count)) }.joined(separator: "、")
        let header = combined("配置 " + numbers + (ids.count > 3 ? " 等 \(ids.count) 个" : ""),
                              strength.summary ?? "", rareLabel ?? "")
        if places.isEmpty { return header + "\n地点 -" }
        return ([header] + places).joined(separator: "\n")
    }
}

struct BattleEnemy: Identifiable {
    struct DropGroup: Identifiable {
        let id: String
        let numbers: [String]
    }

    let name: String
    let dropGroups: [DropGroup]
    var id: String { name }
}

enum WeaponNameColor: Int, CaseIterable {
    case purple = -1, magenta = 0xFF00FF, yellow = 0xFFFF00, cyan = 0x00FFFF
    case orange = 0xFF6600, green = 0x00FF00, red = 0xFF0000

    var title: String {
        switch self {
        case .purple: "紫色"
        case .magenta: "品红"
        case .yellow: "黄色"
        case .cyan: "青色"
        case .orange: "橙色"
        case .green: "绿色"
        case .red: "红色"
        }
    }
}

final class Catalog {
    static let blueArtDataEntry = Entry(id: "blue-art:learning-data", kind: "青天技", name: "习得数据",
                                        alias: "", source: "", edition: "", fields: [])
    static let weaponArtIDs = Set(book.query("""
        with qualifying(id) as (
            select distinct g.a from edge g join entry e on e.id=g.a
            where g.label='已核实武器技' and e.kind='武器'
        )
        select id from qualifying
        union
        select g.b from edge g join qualifying q on q.id=g.a where g.label='重制版同形态资料'
        """).compactMap(\.first))

    static let weaponFills: [String: Int] = {
        guard let url = Bundle.main.url(forResource: "weapon-colors", withExtension: "json",
                                        subdirectory: "Walkthrough/Ebook"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }()

    static let nativeItemColors: [String: Int] = {
        guard let url = Bundle.main.url(forResource: "native-item-colors", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }()

    static func weaponNameColor(_ id: String) -> WeaponNameColor? {
        if let fill = weaponFills[id] { return WeaponNameColor(rawValue: fill) }
        return weaponArtIDs.contains(id) ? .purple : nil
    }

    static let weaponFillsByName: [String: Int] = {
        let names = book.query("select id,name from entry where kind in ('物品','武器','盾牌')")
        let matches = names.compactMap { row -> (name: String, fill: Int)? in
            guard let fill = weaponFills[row[0]] else { return nil }
            return (row[1], fill)
        }
        return Dictionary(grouping: matches, by: \.name).compactMapValues { rows in
            let colors = Set(rows.map(\.fill))
            return colors.count == 1 ? colors.first : nil
        }
    }()

    struct RecipeEquipment {
        let id, name: String
        let isInput: Bool
    }

    static let recipeEquipment = Dictionary(grouping: book.query("""
        select g.a,w.id,w.name,g.label from edge g
        join entry r on r.id=g.a and r.kind='配方'
        join entry w on w.id=g.b
        where g.label in ('强化前装备','获得物品')
        order by g.a,g.label,w.id
        """).filter { weaponFills[$0[1]] != nil || weaponArtIDs.contains($0[1]) }, by: { $0[0] })
        .mapValues { rows in
            rows.map { RecipeEquipment(id: $0[1], name: $0[2], isInput: $0[3] == "强化前装备") }
        }

    private enum MonsterGroupKey: Hashable {
        case recorded(Set<[String]>)
        case sameEncounter(fields: String, model: [String], spawns: Set<[String]>, links: Set<[String]>)
        case unknown(String)
    }

    struct Row: Identifiable {
        let id, name, caption: String
        fileprivate let searchName, text: String
        fileprivate let categoryFilters: [String]
        var shopCity: String { categoryFilters.first ?? "" }
        var isShield: Bool { categoryFilters.contains("盾牌") }
        var isAccessory: Bool { categoryFilters.contains("饰品") }
        var weaponArtDirection: Entry.WeaponArtDirection? = nil
        var savedEquipmentID: UInt32? = nil
    }

    enum MarkFilter: String, CaseIterable {
        case onceOnly = "一次性稀有怪"
        case purple = "紫色菱形"
        case gold = "金色菱形"

        static let materialFilters: [Self] = [.purple, .gold]
    }

    enum GuildTaskFilter: String, CaseIterable {
        case encyclopedia = "奖励百科"
        case dictionary = "奖励辞典"
        case level = "解锁等级"
    }

    enum DissectionFilter: String, CaseIterable {
        case rare = "稀有怪"
        case onceOnly = "唯一稀有怪"
        case rareLoot = "稀有掉落"
    }

    enum DissectionSort: String, CaseIterable {
        case name = "名称"
        case total = "综合解锁交易度"
        case basic = "基本", gem = "宝石", material = "素材", antique = "古董"
        case leather = "皮革", recipe = "配方", equipment = "装具", ancestor = "神祖"
    }

    struct DissectionInfo {
        struct Group {
            let sources: [[String]]
            let products: [[String]]
        }

        let id: String
        let sources: [[String]]
        let groups: [Group]
        let portrait: String?
        let hasRareSource: Bool
        let marks: MonsterMarks
        let tradePointsCaption: String
        let tradePoints: [String: Int]

        func score(_ sort: DissectionSort) -> Int {
            sort == .total ? tradePoints.values.reduce(0, +) : tradePoints[sort.rawValue, default: 0]
        }
    }

    struct Criteria: Hashable {
        let term, filter: String
        let favorites: Set<String>
        let weaponColor: WeaponNameColor?
        let activeGuildTasks: Set<String>?
        let dissectionSort: DissectionSort

        init(query: String, filter: String, favorites: Set<String>, weaponColor: WeaponNameColor? = nil,
             activeGuildTasks: Set<String>? = nil, dissectionSort: DissectionSort = .name) {
            term = Library.normalizedSearch(query)
            self.filter = filter
            self.favorites = filter == "收藏" ? favorites : []
            self.weaponColor = weaponColor
            self.activeGuildTasks = activeGuildTasks
            self.dissectionSort = dissectionSort
        }
    }
    private let rows: [Module: [Row]]
    private let formationsByID: [String: EbookReference.Formation]
    private let arcanaByID: [String: EbookReference.Arcana]
    private let blueArtsByID: [String: EbookReference.BlueArt]
    let profileItems: [String: String]
    private let charactersByID: [String: EbookReference.Character]
    private let careerTiersByID: [String: [Entry]]
    private let monsterGroupsByName: [String: [MonsterConfiguration]]
    private let monsterGroupsByID: [String: MonsterConfiguration]
    private let dissectionsByID: [String: DissectionInfo]
    private let accessoryGuideOnly: Set<String>
    private static let accessoryPairs: [String: (id: String, name: String)] = {
        let aliases = [
            ("guide:饰品图鉴:知性戒指", "item:8324274"),
            ("guide:饰品图鉴:安哥拉绒衣", "item:8324428"),
            ("guide:饰品图鉴:弗拉乔内尔", "item:8323105"),
            ("guide:饰品图鉴:杀戮项链", "item:8324244")
        ]
        let links = book.query("""
            select g.a,g.b,e.name from edge g
            join entry guide on guide.id=g.a and guide.kind='饰品'
            join entry e on e.id=g.b and e.kind='物品'
            where g.label='重制版同形态资料'
            """)
        let records = Set(links + aliases.compactMap { guide, item in
            guard let entry = book.get(item), entry.equipmentFamily == "饰品",
                  book.get(guide)?.kind == "饰品" else { return nil }
            return [guide, item, entry.name]
        })
        let byGuide = Dictionary(grouping: records, by: { $0[0] })
        let byItem = Dictionary(grouping: records, by: { $0[1] })
        return byGuide.compactMapValues { rows in
            guard rows.count == 1, let row = rows.first, byItem[row[1]]?.count == 1 else { return nil }
            return (row[1], row[2])
        }
    }()
    private static let accessoryReplacements = Dictionary(uniqueKeysWithValues:
        accessoryPairs.map { ($0.value.id, $0.key) }
    )
    private var recentResults: [Module: (Criteria, [Row])] = [:]
    private var mapSourceCache: [String: MapSources] = [:]
    private var decompositionCache: [String: [DecompositionSource]] = [:]
    private static let monsterStrengths: [String: MonsterStrength] = {
        guard let url = Bundle.main.url(forResource: "MonsterStrength", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: MonsterStrength].self, from: data)) ?? [:]
    }()
    private let mapsByRegion: [String: [RegionMap]]
    private let guideOnlyRegions: [String: Entry]
    let filters: [Module: [String]]
    let captures: Set<String>
    let dragons: Set<String>
    let mappedIDs: Set<String>
    let available: Bool

    init() {
        let entries = book.query("""
            select \(book.columns),coalesce(s.name||s.alias||s.body,'')
            from entry e left join search s on s.id=e.id
            where e.kind in ('怪物','武器','饰品','子地图','地区','物品','公会任务','常规职业','固定职业','商店')
            order by e.name,e.id
            """)
        profileItems = Dictionary(entries.filter { $0[0].hasPrefix("item:") }.map { ($0[2], $0[0]) },
                                  uniquingKeysWith: { first, _ in first })
        let terms = book.query("""
            select config,place,'monster' from spawn
            union all select s.target,e.name,'monster' from item_source s join entry e on e.id=s.item
            union all select s.item,e.name,'material' from item_source s join entry e on e.id=s.target
            union all select s.item,p.place,'material' from item_source s join spawn p on p.config=s.target
            union all select s.target,e.name,'monster' from edge g join item_source s on s.item=g.a join entry e on e.id=g.b where g.label='捕获物分解'
            union all select g.b,e.name,'material' from edge g join item_source s on s.item=g.a join entry e on e.id=s.target where g.label='捕获物分解'
            union all select g.a,e.name,'guildTask' from edge g join entry e on e.id=g.b
              where g.a glob 'task:*' and g.label in ('讨伐目标配置','目标怪物关联地图','收集目标','领取奖励')
            """)
        let names = Dictionary(grouping: terms, by: { $0[0] })
        let monsterEvidence = Set(book.query("""
            select config from spawn
            union select target from item_source where target glob 'monster:*'
            union select entry from point where entry glob 'monster:*'
            union select a from edge where a glob 'monster:*' and b not glob 'monster:*'
            union select b from edge where b glob 'monster:*' and a not glob 'monster:*'
            """).compactMap(\.first))
        let monsters = entries.filter { $0[1] == "怪物" }
        let namesWithEvidence = Set(monsters.lazy.filter { monsterEvidence.contains($0[0]) }.map { $0[2] })
        // Keep the monster's entry when none of its configurations have usable records.
        let hiddenMonsters = Set(monsters.lazy.filter {
            !monsterEvidence.contains($0[0]) && namesWithEvidence.contains($0[2])
        }.map { $0[0] })
        let monsterGroups = Self.groupMonsters(monsters.filter { !hiddenMonsters.contains($0[0]) })
        monsterGroupsByName = monsterGroups
        monsterGroupsByID = Dictionary(uniqueKeysWithValues: monsterGroups.values.flatMap { groups in
            groups.flatMap { group in group.ids.map { ($0, group) } }
        })
        let dissections = Self.makeDissections(entries: entries, monsters: monsterGroups)
        dissectionsByID = dissections
        available = !entries.isEmpty
        let bundledMaps = WikiMapIndex.shared.submaps.filter { $0.hasSheet }
        let mappedIDs = Set(bundledMaps.map { "map:" + $0.code })
        self.mappedIDs = mappedIDs
        let mapsByRegion = Dictionary(grouping: bundledMaps, by: \.region).mapValues { maps in
            maps.map { RegionMap(id: "map:" + $0.code, name: $0.name, alias: $0.alias) }
        }
        self.mapsByRegion = mapsByRegion
        let regionEntries = Dictionary(grouping: entries.filter { $0[1] == "地区" }, by: { $0[2] })
        let regionNames = Set(mapsByRegion.keys).union(RegionGuideMaps.pages.keys)
        let visibleRegions = Set(regionNames.compactMap { regionEntries[$0]?.first?[0] })
        let guideOnly = RegionGuideMaps.pages.keys.filter { regionEntries[$0] == nil }.map { name in
            Entry(id: "region-guide:" + name, kind: "地区", name: name, alias: "",
                  source: "爱生活", edition: "", fields: [])
        }
        guideOnlyRegions = Dictionary(uniqueKeysWithValues: guideOnly.map { ($0.id, $0) })
        captures = Set(book.query("select distinct s.target from item_source s join entry e on e.id=s.item where json_extract(e.fields,'$[0][1]')='捕获物'").compactMap(\.first))
        // The extracted model families identify dragons and wyverns.
        let races = book.query("""
            select config,code from model where code in ('MM0010','MK0020')
            """)
        dragons = Set(races.map { $0[0] })
        var grouped: [Module: [Entry]] = [:]
        var ownedEquipmentEntries: [Entry] = []
        var searchText: [String: String] = [:]
        var accessoryGuideOnly = Set<String>()
        for columns in entries {
            guard !hiddenMonsters.contains(columns[0]) else { continue }
            let entry = book.decode(columns)
            guard let module = Module.forEntry(entry) else { continue }
            if entry.kind == "物品", entry.equipment {
                ownedEquipmentEntries.append(entry)
            }
            if module == .accessory {
                if Self.accessoryReplacements[entry.id] != nil { continue }
                if entry.kind == "饰品", Self.accessoryPairs[entry.id] == nil {
                    accessoryGuideOnly.insert(entry.id)
                }
            }
            if module == .material, entry.value("分类") != "素材" { continue }
            if module == .monsterDissection, dissections[entry.id]?.id != entry.id { continue }
            if module == .map, !visibleRegions.contains(entry.id) { continue }
            let dissectionTerms = dissections[entry.id].map { info in
                info.sources.map { $0[1] } + info.groups.flatMap { $0.products.map { $0[1] } }
            } ?? []
            let related = Set(names[entry.id, default: []].map { $0[1] } + dissectionTerms).joined(separator: " ")
            let alternate = Self.accessoryPairs[entry.id]?.name ?? ""
            let shieldType = entry.equipmentFamily == "盾牌" ? "盾牌" : ""
            let own = Library.normalizedSearch(combined(entry.name, entry.alias, entry.value("所属地区"), alternate, shieldType))
                + " " + columns[7]
            grouped[module, default: []].append(entry)
            let submaps = module == .map ?
                (mapsByRegion[entry.name, default: []].map { $0.name + " " + $0.alias } +
                 RegionGuideMaps.pages[entry.name, default: []].map(\.title) +
                 [RegionGuideMaps.sourceNames[entry.name] ?? ""]).map(Library.normalizedSearch).joined(separator: " ") : ""
            let shopLocation = module == .shop ? combined(entry.value("城市"), MaterialProgressRules.shopDistricts(entry.id)) : ""
            searchText[entry.id] = module == .shop
                ? Library.normalizedSearch(combined(entry.name, entry.alias, shopLocation))
                : own + " " + Library.normalizedSearch(related) + " " + submaps
        }
        grouped[.map, default: []].append(contentsOf: guideOnly)
        for entry in guideOnly { searchText[entry.id] = Library.normalizedSearch(entry.name) }
        self.accessoryGuideOnly = accessoryGuideOnly
        var catalogRows = grouped.mapValues { entries in
            entries.sorted(by: Self.isOrderedBefore).map { entry in
                Row(id: entry.id, name: Self.title(entry), caption: dissections[entry.id]?.tradePointsCaption ?? Self.caption(entry),
                    searchName: Library.normalizedSearch(Self.title(entry)),
                    text: searchText[entry.id] ?? "",
                    categoryFilters: entry.kind == "固定职业" ? ["固定职业"] :
                        entry.kind == "商店" ? [entry.value("城市")] :
                        entry.equipmentFamily == "盾牌" ? ["盾牌"] :
                        ["种类", "类型", "类别", "所属公会"].map { entry.value($0) },
                    weaponArtDirection: entry.equipmentFamily == "武器" ? entry.weaponArtDirection : nil)
            }
        }
        catalogRows[.myEquipment] = ownedEquipmentEntries.sorted(by: Self.isOrderedBefore).compactMap { entry -> Row? in
            guard let family = entry.equipmentFamily, let id = UInt32(entry.number) else { return nil }
            let name = Library.normalizedSearch(entry.name)
            return Row(id: entry.id, name: entry.name, caption: combined(family, entry.value("尺寸")), searchName: name,
                       text: Library.normalizedSearch(combined(entry.name, entry.alias, family, entry.value("种类"))),
                       categoryFilters: [family], weaponArtDirection: entry.weaponArtDirection, savedEquipmentID: id)
        }
        let weapons = book.weapons
        let roots = weapons.rows.filter { weapons.incoming[$0.id] == nil && weapons.outgoing[$0.id] != nil }
        let rootNames = Dictionary(grouping: roots, by: { $0.entry.name })
        catalogRows[.weaponTree] = roots.sorted { Self.isOrderedBefore($0.entry, $1.entry) }.map { root in
            let entry = root.entry
            let type = WeaponCatalog.category(for: entry)
            let description = rootNames[entry.name, default: []].count > 1 ? entry.value("说明") : ""
            return Row(id: entry.id, name: entry.name, caption: combined(type, entry.value("尺寸"), description),
                       searchName: Library.normalizedSearch(entry.name),
                       text: ([entry.name, description, type] + root.aliases).map(Library.normalizedSearch).joined(separator: " "),
                       categoryFilters: [type])
        }
        let reference = EbookReference.bundled
        let formations = reference?.formations ?? []
        let formationGroups = ["站位与升阶", "进化与最高阶"]
        formationsByID = Dictionary(uniqueKeysWithValues: formations.map { ($0.entryID, $0) })
        catalogRows[.formation] = formationGroups.flatMap { group in
            formations.filter { $0.group == group }.sorted {
                $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }.map { formation in
                Row(id: formation.entryID, name: formation.title,
                    caption: combined(formation.group, formation.subtitle),
                    searchName: Library.normalizedSearch(formation.title),
                    text: Library.normalizedSearch(combined(formation.title, formation.subtitle)),
                    categoryFilters: [formation.group])
            }
        }
        let arcana = reference?.arcana ?? []
        arcanaByID = Dictionary(uniqueKeysWithValues: arcana.map { ($0.entryID, $0) })
        catalogRows[.arcana] = arcana.map { spell in
            Row(id: spell.entryID, name: spell.title, caption: spell.participants,
                searchName: Library.normalizedSearch(spell.title),
                text: Library.normalizedSearch(combined(spell.title, spell.leader, spell.members)),
                categoryFilters: [])
        }
        let blueArts = reference?.blueArts ?? []
        blueArtsByID = Dictionary(uniqueKeysWithValues: blueArts.map { ($0.entryID, $0) })
        let blueArtData = Self.blueArtDataEntry
        let blueArtDataRow = Row(id: blueArtData.id, name: blueArtData.name, caption: "装备形态、熟练度与剧情条件",
                                 searchName: Library.normalizedSearch(blueArtData.name),
                                 text: Library.normalizedSearch("青天技习得数据 青天技习得条件"), categoryFilters: [])
        catalogRows[.blueArt] = [blueArtDataRow] + blueArts.map { skill in
            let rules = BlueArtLearning.byGuideID[skill.id, default: []]
            let search = [skill.title, skill.character ?? "", skill.weapon ?? ""]
                + rules.flatMap { [$0.name, $0.equipment] }
            return Row(id: skill.entryID, name: skill.title,
                caption: combined(skill.category, skill.character ?? skill.weapon ?? ""),
                searchName: Library.normalizedSearch(skill.title),
                text: Library.normalizedSearch(search.joined(separator: " ")),
                categoryFilters: [skill.category])
        }
        var seenBlueArtCategories = Set<String>()
        let blueArtCategories = blueArts.map(\.category).filter { seenBlueArtCategories.insert($0).inserted }
        let characters = reference?.characters ?? []
        charactersByID = Dictionary(uniqueKeysWithValues: characters.map { ($0.entryID, $0) })
        catalogRows[.character] = characters.map { character in
            let name = Library.normalizedSearch(character.title)
            return Row(id: character.entryID, name: character.title, caption: character.group,
                       searchName: name, text: name, categoryFilters: [])
        }
        let tiers = book.query("""
            select \(book.columns),g.b
            from edge g join entry e on e.id=g.a
            where g.label='所属职业' and e.kind='职业档位'
            """)
        let tierOrder = ["基础", "专家", "熟练", "大师", "领主", "传说"]
        careerTiersByID = Dictionary(grouping: tiers, by: { $0[7] }).mapValues { group in
            group.map(book.decode).sorted {
                let left = tierOrder.firstIndex(of: $0.value("内部等级")) ?? tierOrder.count
                let right = tierOrder.firstIndex(of: $1.value("内部等级")) ?? tierOrder.count
                return (left, $0.id) < (right, $1.id)
            }
        }
        rows = catalogRows
        filters = [
            .shop: [ShopDirectory.purchasableFilter],
            .myEquipment: ["武器", "饰品", "盾牌"],
            .monster: MarkFilter.allCases.map(\.rawValue) + ["稀有怪", "龙族", "可捕获", "收藏"],
            .material: MarkFilter.materialFilters.map(\.rawValue),
            .monsterDissection: DissectionFilter.allCases.map(\.rawValue),
            .weapon: [Self.limitedEquipmentFilter, EquipmentSpecialEffects.filter] + WeaponCatalog.types,
            .weaponTree: WeaponCatalog.types,
            .formation: formationGroups,
            .blueArt: blueArtCategories,
            .career: ["战斗", "术法", "道具", "道具战斗", "术法战斗", "固定职业"],
            .accessory: [Self.limitedEquipmentFilter, Self.accessoryGrowthFilter] + Set(grouped[.accessory, default: []].map { $0.value("类别") })
                .subtracting([""]).sorted(),
            .guildTask: GuildTaskFilter.allCases.map(\.rawValue) +
                Set(grouped[.guildTask, default: []].map { $0.value("所属公会") })
                .subtracting([""]).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        ]
    }

    static let materialPlaythroughLimits: [String: Int] = {
        guard let url = Bundle.main.url(forResource: "material-playthrough-limits", withExtension: "json",
                                        subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return ((try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]).filter {
            (1...5).contains($0.value)
        }
    }()

    static let limitedEquipmentFilter = "限量"
    private static let equipmentPlaythroughLimits: [String: Int] = {
        guard let url = Bundle.main.url(forResource: "equipment-playthrough-limits", withExtension: "json",
                                        subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return ((try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]).filter {
            (1...2).contains($0.value)
        }
    }()

    static func equipmentLimit(_ id: String) -> Int? {
        equipmentPlaythroughLimits[accessoryGameID(id) ?? id]
    }

    private static let marksByConfiguration: [String: MonsterMarks] = {
        let once = book.query("""
            select distinct s.config from spawn s join entry e on e.id=s.config
            where s.once_only=1 and s.origin='野外刷新' and exists (
                select 1 from json_each(e.fields) f
                where f.value->>0='怪物类型' and f.value->>1 like '%稀有怪%'
            )
            """)
        var results = Dictionary(uniqueKeysWithValues: once.map { ($0[0], MonsterMarks.onceOnly) })
        guard !materialPlaythroughLimits.isEmpty,
              let data = try? JSONEncoder().encode(materialPlaythroughLimits),
              let limits = String(data: data, encoding: .utf8) else { return results }
        let drops = book.query("""
            with limitedItems as (select key as item,value as maximum from json_each(?1))
            select s.target,l.maximum from item_source s
            join limitedItems l on l.item=s.item where s.target glob 'monster:*'
            union
            select s.target,l.maximum from item_source s
            join edge g on g.a=s.item and g.label='捕获物分解'
            join limitedItems l on l.item=g.b where s.target glob 'monster:*'
            """, [limits])
        for row in drops {
            guard let maximum = Int(row[1]) else { continue }
            results[row[0], default: []].insert(maximum <= 2 ? .purpleDrop : .goldDrop)
        }
        return results
    }()

    func dissection(_ id: String) -> DissectionInfo? { dissectionsByID[id] }

    private static func makeDissections(entries: [[String]], monsters: [String: [MonsterConfiguration]]) -> [String: DissectionInfo] {
        let products = Dictionary(grouping: book.query("""
            select d.a,e.id,e.name,coalesce(d.amount,'') from relation_detail d
            join entry e on e.id=d.b
            where d.label='捕获物分解'
            order by d.a,d.rowid
            """), by: { $0[0] })
        let sources = Dictionary(grouping: book.query("""
            select distinct s.item,e.id,e.name,
                   exists(select 1 from json_each(e.fields) f
                          where f.value->>0='怪物类型' and f.value->>1 like '%稀有怪%'),
                   exists(select 1 from model where config=e.id)
            from item_source s join entry e on e.id=s.target and e.kind='怪物'
            join entry capture on capture.id=s.item
            where json_extract(capture.fields,'$[0][1]')='捕获物'
            order by 1,4 desc,5 desc,3,2
            """), by: { $0[0] })
        let captures = entries.filter { products[$0[0]] != nil }.map(book.decode)
        let namedGroups = Dictionary(grouping: captures) { [$0.name, $0.value("出售获得交易点")] }
        return Dictionary(uniqueKeysWithValues: namedGroups.values.flatMap { variants -> [(String, DissectionInfo)] in
            let ids = variants.map(\.id).sorted()
            let id = ids.first(where: { sources[$0] != nil }) ?? ids[0]
            let entry = variants[0]
            let encounters = ids.flatMap { sources[$0, default: []] }
            var groupSources: [[[String]]: Set<[String]>] = [:]
            var orderedProducts: [[[String]]] = []
            for variant in ids {
                let rows = products[variant, default: []].map { Array($0.dropFirst()) }
                if groupSources[rows] == nil { orderedProducts.append(rows) }
                groupSources[rows, default: []].formUnion(sources[variant, default: []].map { [$0[1], $0[2]] })
            }
            let groups = orderedProducts.map { rows in
                DissectionInfo.Group(sources: groupSources[rows, default: []].sorted { ($0[1], $0[0]) < ($1[1], $1[0]) },
                                     products: rows)
            }
            var marks = monsterMarks(for: encounters.map { $0[1] })
            for row in orderedProducts.flatMap({ $0 }) {
                if let limit = materialPlaythroughLimits[row[0]] {
                    marks.insert(limit <= 2 ? .purpleDrop : .goldDrop)
                }
            }
            let monsterName = String(entry.name.dropFirst("捕获的".count))
            let portrait = encounters.first(where: { $0[4] == "1" })?[1]
                ?? encounters.first?[1] ?? monsters[monsterName]?.first?.id
            let tradePointsCaption = entry.value("出售获得交易点")
            var tradePoints: [String: Int] = [:]
            for gain in tradePointsCaption.components(separatedBy: "、") {
                let parts = gain.components(separatedBy: " +")
                if parts.count == 2, let amount = Int(parts[1]) { tradePoints[parts[0]] = amount }
            }
            let encounterLinks = Set(encounters.map { [$0[1], $0[2]] }).sorted { ($0[1], $0[0]) < ($1[1], $1[0]) }
            let info = DissectionInfo(id: id, sources: encounterLinks, groups: groups, portrait: portrait,
                                      hasRareSource: encounters.contains { $0[3] == "1" },
                                      marks: marks, tradePointsCaption: tradePointsCaption, tradePoints: tradePoints)
            return ids.map { ($0, info) }
        })
    }

    static func monsterMarks(for ids: some Sequence<String>) -> MonsterMarks {
        ids.reduce(into: MonsterMarks()) { marks, id in
            marks.formUnion(marksByConfiguration[id, default: []])
        }
    }

    func monsterMarks(named name: String) -> MonsterMarks {
        monsterConfigurations(named: name).reduce(into: MonsterMarks()) { marks, configuration in
            marks.formUnion(configuration.marks)
        }
    }

    private static func groupMonsters(_ monsters: [[String]]) -> [String: [MonsterConfiguration]] {
        let dropRows = Dictionary(grouping: book.query("""
            select target,item,method,amount,chance,note from item_source where target glob 'monster:*'
            """), by: { $0[0] })
        let spawns = Dictionary(grouping: book.query("""
            select distinct s.config,s.map,s.place,s.origin,s.once_only,s.rules,s.br,coalesce(m.marker,''),s.point,s.resource
            from spawn s left join marker m on m.map=s.map and m.point=s.point
            and m.resource=s.resource and m.type='enemy'
            """), by: { $0[0] })
        let models = Dictionary(uniqueKeysWithValues: book.query("""
            select config,code,material from model
            """).map { ($0[0], Array($0.dropFirst())) })
        let links = Dictionary(grouping: book.query("""
            select a,b,label,'out' from edge where a glob 'monster:*' and b not glob 'monster:*'
            union all
            select b,a,label,'in' from edge where b glob 'monster:*' and a not glob 'monster:*'
            """), by: { $0[0] })

        return Dictionary(grouping: monsters, by: { $0[2] }).mapValues { entries in
            let groups = Dictionary(grouping: entries) { entry -> MonsterGroupKey in
                let id = entry[0]
                if let rows = dropRows[id] { return .recorded(Set(rows.map { Array($0.dropFirst()) })) }
                // Missing loot alone is insufficient. Merge only duplicate documented encounters.
                guard let rows = spawns[id], let model = models[id] else { return .unknown(id) }
                return .sameEncounter(fields: entry[5], model: model, spawns: Set(rows.map { Array($0.dropFirst()) }),
                                      links: Set(links[id, default: []].map { Array($0.dropFirst()) }))
            }
            return groups.values.map { entries in
                let sortedIDs = entries.map { $0[0] }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                let rowsByMap = Dictionary(grouping: sortedIDs.flatMap { spawns[$0, default: []] },
                                           by: { WikiMapIndex.shared.canonical($0[1]) })
                let locations = rowsByMap.map { map, rows in
                    let name = rows[0][2]
                    let names = name.components(separatedBy: " · ")
                    let place = names.count == 2 && names[0] == names[1] ? names[0] : name
                    let markers = rows.sorted {
                        (Int($0[8]) ?? -1, $0[7]) < (Int($1[8]) ?? -1, $1[7])
                    }.map { $0[7] }
                    return MapLocation(map: map, place: place, markers: markers)
                }.sorted { ($0.place, $0.map) < ($1.place, $1.map) }
                let strength = sortedIDs.compactMap { monsterStrengths[$0] }.min() ?? .unknown
                let rareCount = entries.count { book.decode($0).value("怪物类型").contains("稀有怪") }
                let rareLabel = rareCount == 0 ? nil : rareCount == entries.count ? "稀有怪" : "含稀有配置"
                return MonsterConfiguration(ids: sortedIDs, locations: locations, strength: strength,
                                            rareLabel: rareLabel, marks: monsterMarks(for: sortedIDs))
            }.sorted {
                if $0.strength != $1.strength { return $0.strength < $1.strength }
                return $0.id.localizedStandardCompare($1.id) == .orderedAscending
            }
        }
    }

    func entry(for id: String) -> Entry? {
        if id == Self.blueArtDataEntry.id { return Self.blueArtDataEntry }
        if let region = guideOnlyRegions[id] { return region }
        if let formation = formationsByID[id] {
            return Entry(id: id, kind: "阵型", name: formation.title, alias: formation.subtitle,
                         source: "", edition: "", fields: [])
        }
        if let spell = arcanaByID[id] {
            return Entry(id: id, kind: "禁咒", name: spell.title, alias: "",
                         source: "", edition: "", fields: [])
        }
        if let skill = blueArtsByID[id] {
            return Entry(id: id, kind: "青天技", name: skill.title, alias: "",
                         source: "", edition: "", fields: [])
        }
        return book.get(id)
    }

    func careerTiers(for id: String) -> [Entry] {
        careerTiersByID[id, default: []]
    }

    func character(for id: String) -> EbookReference.Character? {
        charactersByID[id]
    }

    func blueArt(for id: String) -> EbookReference.BlueArt? {
        blueArtsByID[id]
    }

    var blueArtsInGuideOrder: [EbookReference.BlueArt] {
        blueArtsByID.values.sorted { $0.id < $1.id }
    }

    func arcana(for id: String) -> EbookReference.Arcana? {
        arcanaByID[id]
    }

    func formation(for id: String) -> EbookReference.Formation? {
        formationsByID[id]
    }

    func monsterConfigurations(named name: String) -> [MonsterConfiguration] {
        monsterGroupsByName[name, default: []]
    }

    func regionMaps(named name: String) -> [RegionMap] {
        mapsByRegion[name, default: []]
    }

    func regionName(forSubmap id: String) -> String? {
        mapsByRegion.first { $0.value.contains { $0.id == id } }?.key
    }

    func currentMapEntries(code: String) -> (region: Entry?, submap: Entry?) {
        let canonicalCode = WikiMapIndex.shared.canonical(code)
        let submap = entry(for: "map:" + canonicalCode)
        let regionID = book.query("""
            select g.b from edge g join entry area on area.id=g.b and area.kind='地区'
            where g.label='所属地区' and g.a in (?1,?2)
            order by g.a<>?1, g.b limit 1
            """, ["map:" + code, "map:" + canonicalCode]).first?.first
        let fallbackRegionID = "area:" + code.prefix { $0 != "_" }
        let region = entry(for: regionID ?? fallbackRegionID)
        return (region?.kind == "地区" ? region : nil, submap?.kind == "子地图" ? submap : nil)
    }

    struct DecompositionSource: Identifiable, Sendable {
        let equipment: Entry
        let amount: String
        var id: String { equipment.id }
    }

    struct DismantleMaterial: Identifiable, Sendable {
        let id, name: String
        var quantity: Int
        var unknownQuantity = false

        func missing(in stock: [UInt32: Int]) -> Int {
            let held = UInt32(id.dropFirst("item:".count)).flatMap { stock[$0] } ?? 0
            return max(0, quantity - held)
        }
    }

    struct DismantleRecipe: Sendable {
        let id, name, output: String
        let base: DismantleMaterial?
        let materials: [DismantleMaterial]
        let requirements: [DismantleMaterial]
        let fee: Int?
        let yield: Int
    }

    struct DismantlePlan: Sendable {
        var steps: [DismantleRecipe] = []
        var materials: [String: DismantleMaterial] = [:]
        var requirements: [String: DismantleMaterial] = [:]
        var base: DismantleMaterial?
        var heldStartingEquipment: String?
        var blockedInputs: [String: Set<MaterialProgressRules.LockReason>] = [:]
        var hasUnknownFee = false
        var fee = 0

        func lockReasons(for ids: some Sequence<String>) -> Set<MaterialProgressRules.LockReason> {
            ids.reduce(into: []) { $0.formUnion(blockedInputs[$1, default: []]) }
        }

        func difficulty(stock: [UInt32: Int]) -> (Int, Int, Int, Int, Int) {
            var inputs = materials
            if let base { inputs[base.id, default: base].quantity = (materials[base.id]?.quantity ?? 0) + base.quantity }
            let missingMaterials = inputs.values.map { $0.missing(in: stock) }
            let missingRequirements = requirements.values.count { $0.missing(in: stock) > 0 }
            return (blockedInputs.count, steps.count, inputs.values.count(where: \.unknownQuantity),
                    missingMaterials.reduce(0, +) + missingRequirements,
                    missingMaterials.count { $0 > 0 } + missingRequirements)
        }

        fileprivate func adding(_ recipe: DismantleRecipe) -> Self {
            var result = self
            result.steps.append(recipe)
            result.fee += recipe.fee ?? 0
            result.hasUnknownFee = hasUnknownFee || recipe.fee == nil
            for material in recipe.materials {
                var total = result.materials[material.id] ?? DismantleMaterial(id: material.id, name: material.name, quantity: 0)
                total.quantity += material.quantity
                total.unknownQuantity = total.unknownQuantity || material.unknownQuantity
                result.materials[material.id] = total
            }
            for requirement in recipe.requirements { result.requirements[requirement.id] = requirement }
            return result
        }
    }

    func decompositionSources(for item: String) -> [DecompositionSource] {
        if let cached = decompositionCache[item] { return cached }
        let sources = book.query("""
            select \(book.columns),coalesce(d.amount,'')
            from edge g join entry e on e.id=g.a left join relation_detail d using(a,b,label)
            where g.b=? and g.label='装备拆解'
            order by cast(d.amount as integer) desc,e.name,e.id
            """, [item]).map { DecompositionSource(equipment: book.decode($0), amount: $0[7]) }
        decompositionCache[item] = sources
        return sources
    }

    private static let dismantleRecipes: [String: [DismantleRecipe]] = {
        let rows = book.query("""
            select output.b,r.id,r.name,coalesce(f.value->>1,''),
                   coalesce(cost.label,''),coalesce(i.id,''),coalesce(i.name,''),coalesce(d.amount,''),
                   coalesce(product.amount,'1')
            from edge output join entry r on r.id=output.a and r.kind='配方'
            left join relation_detail product on (product.a,product.b,product.label)=(output.a,output.b,output.label)
            left join json_each(r.fields) f on f.value->>0 in ('费用','改造费用（金）')
            left join edge cost on cost.a=r.id and cost.label in ('消耗材料','强化前装备','需持有贵重物品')
            left join entry i on i.id=cost.b left join relation_detail d on (d.a,d.b,d.label)=(cost.a,cost.b,cost.label)
            where output.label='获得物品' and not exists (
                select 1 from json_each(r.fields) j where j.value->>0='配方范围' and j.value->>1='自动专用'
            )
            order by r.id,i.id
            """)
        let recipes = Dictionary(grouping: rows, by: { $0[1] }).values.compactMap { recipeRows -> DismantleRecipe? in
            guard let header = recipeRows.first else { return nil }
            func materials(_ label: String) -> [DismantleMaterial] {
                recipeRows.filter { $0[4] == label && !$0[5].isEmpty }.map { row in
                    let amount = Int(row[7])
                    return DismantleMaterial(id: row[5], name: row[6],
                                            quantity: label == "消耗材料" ? amount ?? 0 : 1,
                                            unknownQuantity: label == "消耗材料" && amount == nil)
                }
            }
            return DismantleRecipe(id: header[1], name: header[2], output: header[0], base: materials("强化前装备").first,
                                   materials: materials("消耗材料"), requirements: materials("需持有贵重物品"),
                                   fee: Int(header[3].replacingOccurrences(of: ",", with: "")),
                                   yield: max(1, Int(header[8]) ?? 1))
        }
        return Dictionary(grouping: recipes.sorted { $0.id < $1.id }, by: \.output)
    }()

    func craftingRecipes(for item: String) -> [DismantleRecipe] { Self.dismantleRecipes[item, default: []] }

    static func dismantlePlans(for item: String, sources: [DecompositionSource], fromScratch: Bool,
                               allowsTargetMaterial: Bool, allowsRareMaterials: Bool, progress: MaterialSaveProgress?) -> [String: DismantlePlan] {
        let equipmentIDs = Set(sources.map(\.id))
        let stock = fromScratch ? [:] : progress?.craftingInventory ?? [:]
        let available = progress?.craftingInventory
        let recipes = Self.dismantleRecipes
        var frontier = sources.map(\.id)
        var seen: Set<String> = []
        var options: [DismantleRecipe] = []
        var plans: [String: DismantlePlan] = [:]
        func isHeld(_ id: String) -> Bool {
            (UInt32(id.dropFirst("item:".count)).flatMap { stock[$0] } ?? 0) > 0
        }
        func allowsInput(_ input: DismantleMaterial) -> Bool {
            (allowsTargetMaterial || input.id != item)
                && (allowsRareMaterials || !(1...2).contains(Self.materialPlaythroughLimits[input.id] ?? 0))
        }
        while let output = frontier.popLast() {
            if Task.isCancelled { return [:] }
            guard seen.insert(output).inserted else { continue }
            if isHeld(output) { plans[output] = DismantlePlan(heldStartingEquipment: output) }
            for recipe in recipes[output, default: []] {
                guard recipe.materials.allSatisfy(allowsInput), recipe.base.map(allowsInput) ?? true else { continue }
                options.append(recipe)
                if let base = recipe.base { frontier.append(base.id) }
            }
        }
        var materialLocks: [String: Set<MaterialProgressRules.LockReason>] = [:]
        var requirementLocks: [String: Set<MaterialProgressRules.LockReason>] = [:]
        func checkAvailability(_ plan: DismantlePlan) -> DismantlePlan {
            guard let progress, let available else { return plan }
            let rules = MaterialProgressRules.bundled
            var checked = plan
            // Check aggregate quantities so the same units of stock cannot cover two steps.
            var requiredMaterials = plan.materials
            if let base = plan.base { requiredMaterials[base.id, default: base].quantity = (plan.materials[base.id]?.quantity ?? 0) + base.quantity }
            for material in requiredMaterials.values {
                let held = UInt32(material.id.dropFirst("item:".count)).flatMap { available[$0] } ?? 0
                guard material.quantity > held || (material.unknownQuantity && held == 0) else { continue }
                let locks = materialLocks[material.id] ?? rules.locks(acquiring: material.id, progress: progress)
                materialLocks[material.id] = locks
                if !locks.isEmpty { checked.blockedInputs[material.id, default: []].formUnion(locks) }
            }
            for requirement in plan.requirements.values where requirement.missing(in: available) > 0 {
                let locks = requirementLocks[requirement.id] ?? rules.locks(
                    materials: [String](), requirements: [requirement.id], progress: progress)
                requirementLocks[requirement.id] = locks
                if !locks.isEmpty { checked.blockedInputs[requirement.id, default: []].formUnion(locks) }
            }
            return checked
        }
        // Every recipe adds an upgrade step. Relax routes from valid starting points
        // so conversion cycles cannot appear in the chosen path.
        var changed = true
        while changed {
            if Task.isCancelled { return [:] }
            changed = false
            for recipe in options {
                let preceding: DismantlePlan
                if let base = recipe.base {
                    if let plan = plans[base.id] {
                        preceding = plan
                    } else if fromScratch && recipes[base.id, default: []].isEmpty {
                        preceding = DismantlePlan(base: base)
                    } else {
                        continue
                    }
                } else {
                    preceding = DismantlePlan()
                }
                let candidate = checkAvailability(preceding.adding(recipe))
                // In current-stage mode use a held predecessor ahead of a fresh chain.
                if let existing = plans[recipe.output] {
                    let startsHeld = !fromScratch && candidate.heldStartingEquipment != nil
                    let existingStartsHeld = !fromScratch && existing.heldStartingEquipment != nil
                    guard startsHeld == existingStartsHeld
                        ? candidate.difficulty(stock: stock) < existing.difficulty(stock: stock) : startsHeld else { continue }
                }
                plans[recipe.output] = candidate
                changed = true
            }
        }
        if !fromScratch {
            for source in sources where plans[source.id]?.heldStartingEquipment == nil {
                let stage = options.lazy.filter { $0.output == source.id }.map { recipe in
                    checkAvailability(DismantlePlan(base: recipe.base).adding(recipe))
                }.min { $0.difficulty(stock: stock) < $1.difficulty(stock: stock) }
                if let stage { plans[source.id] = stage }
            }
        }
        return plans.filter { id, _ in equipmentIDs.contains(id) }
    }

    func hasDismantleRecipe(for equipment: String) -> Bool { Self.dismantleRecipes[equipment] != nil }

    func walkthroughMapLinks() -> WalkthroughMapLinks {
        let regions = rows[.map, default: []].compactMap { row in
            book.get(row.id).map { entry in
                (id: row.id, names: [entry.name, entry.alias], maps: regionMaps(named: entry.name))
            }
        }
        return WalkthroughMapLinks(regions: regions)
    }

    func mapSources(for entry: Entry) -> MapSources {
        guard mappedIDs.contains(entry.id) else { return MapSources(materials: [], monsters: [], chests: []) }
        if let cached = mapSourceCache[entry.id] { return cached }
        let mapIDs = WikiMapIndex.shared.idsJSON(for: entry.number)

        let materials = book.query("""
            select distinct e.id,e.name,m.marker
            from item_source s join entry e on e.id=s.item
            join marker m on m.map=s.map and m.marker=s.marker and m.type='dig'
            where s.map in (select value from json_each(?)) and m.u is not null and m.v is not null
            order by e.name,e.id,m.marker
            """, [mapIDs])
        let monsters = book.query("""
            select distinct e.id,e.name,m.marker,exists(
                select 1 from json_each(e.fields) f
                where f.value->>0='怪物类型' and f.value->>1 like '%稀有怪%'
            ),s.once_only
            from spawn s join entry e on e.id=s.config
            join marker m on m.map=s.map and m.point=s.point and m.resource=s.resource and m.type='enemy'
            where s.map in (select value from json_each(?)) and m.u is not null and m.v is not null
            order by e.name,e.id,m.marker
            """, [mapIDs])
        let chestRows = book.query("""
            select distinct m.marker,m.point,coalesce(e.id,''),coalesce(e.name,''),coalesce(d.amount,'')
            from marker m
            left join edge g on g.a=m.marker and g.label in ('宝箱奖励','宝箱内容')
            left join entry e on e.id=g.b
            left join relation_detail d on (d.a,d.b,d.label)=(g.a,g.b,g.label)
            where m.map in (select value from json_each(?)) and m.type='chest' and m.u is not null and m.v is not null
            order by m.point,m.marker,e.name,e.id,d.amount
            """, [mapIDs])

        func grouped(_ rows: [[String]], monsters: Bool) -> [MapSourceRow] {
            Dictionary(grouping: rows, by: { monsters ? $0[1] : $0[0] }).compactMap { key, group -> MapSourceRow? in
                guard let first = group.first else { return nil }
                var marks: MonsterMarks = monsters ? Self.monsterMarks(for: group.map { $0[0] }) : []
                let isRare = monsters && group.contains { $0[3] == "1" }
                if monsters && !group.contains(where: { $0[3] == "1" && $0[4] == "1" }) {
                    marks.remove(.onceOnly)
                }
                return MapSourceRow(id: monsters ? "monster:" + key : key, name: first[1],
                                    route: Route(id: first[0], point: monsters ? first[2] : ""),
                                    markers: Set(group.map { $0[2] }), isRare: isRare, marks: marks)
            }.sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
        }

        let chests = Dictionary(grouping: chestRows, by: { $0[0] }).map { marker, rows in
            let rewards = rows.filter { !$0[2].isEmpty }.map { MapChest.Reward(id: $0[2], name: $0[3], amount: $0[4]) }
            return MapChest(id: marker, number: rows[0][1], rewards: rewards)
        }.sorted { (Int($0.number) ?? 0, $0.id) < (Int($1.number) ?? 0, $1.id) }
        let sources = MapSources(materials: grouped(materials, monsters: false),
                                 monsters: grouped(monsters, monsters: true), chests: chests)
        mapSourceCache[entry.id] = sources
        return sources
    }

    func monsterConfiguration(_ id: String) -> MonsterConfiguration? {
        monsterGroupsByID[id]
    }

    func battleEnemies(configurations: [Int]) -> [BattleEnemy] {
        let entries = configurations.compactMap { entry(for: "monster:\($0)") }
        let byName = Dictionary(grouping: entries, by: \.name)
        var names = Set<String>()
        return entries.compactMap { enemy in
            guard names.insert(enemy.name).inserted, let opponents = byName[enemy.name] else { return nil }
            let keys = opponents.map { monsterConfiguration($0.id)?.id ?? $0.id }
            let members = Dictionary(grouping: zip(keys, opponents), by: { $0.0 })
            var seen = Set<String>()
            let groups = keys.compactMap { key -> BattleEnemy.DropGroup? in
                guard seen.insert(key).inserted, let group = members[key], let first = group.first else { return nil }
                // The dictionary key can name a config that did not enter this battle.
                return BattleEnemy.DropGroup(id: first.1.id, numbers: group.map { $0.1.number })
            }
            return BattleEnemy(name: enemy.name, dropGroups: groups)
        }
    }

    func monsterStrength(_ id: String) -> MonsterStrength {
        monsterConfiguration(id)?.strength ?? Self.monsterConfigurationStrength(id)
    }

    static func monsterConfigurationStrength(_ id: String) -> MonsterStrength {
        monsterStrengths[id] ?? .unknown
    }

    func canShowMap(_ location: MapLocation) -> Bool {
        mappedIDs.contains("map:" + location.map) && !location.markers.isEmpty
    }

    func mergingMonsterRows(_ rows: [[String]]) -> [[String]] {
        var seen = Set<[String]>()
        return rows.compactMap { record in
            var row = record
            if let group = monsterConfiguration(row[0]) { row[0] = group.id }
            return seen.insert(row).inserted ? row : nil
        }
    }

    func visibleRoute(_ route: Route) -> Route? {
        if route.id.hasPrefix("map:") {
            return Route(id: "map:" + WikiMapIndex.shared.canonical(String(route.id.dropFirst(4))), point: route.point)
        }
        if let group = monsterConfiguration(route.id) { return Route(id: group.id, point: route.point) }
        if let capture = dissection(route.id) { return Route(id: capture.id, point: route.point) }
        guard let replacement = Self.accessoryReplacements[route.id] else { return route }
        return Route(id: replacement, point: route.point)
    }

    static func accessoryGameID(_ id: String) -> String? {
        accessoryPairs[id]?.id
    }

    private static let accessoryGrowthFilter = "成长与经验"
    private static let growthTagsByItem: [String: [String]] = {
        guard let url = Bundle.main.url(forResource: "accessory-growth", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }()

    static func accessoryGrowthTags(_ id: String) -> [String] {
        growthTagsByItem[accessoryGameID(id) ?? id] ?? []
    }

    struct AccessoryStat: Decodable, Identifiable {
        let title: String
        let value: String
        var id: String { title }
    }

    static let accessoryStats: [String: [AccessoryStat]] = {
        guard let url = Bundle.main.url(forResource: "accessory-stats", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [AccessoryStat]].self, from: data)) ?? [:]
    }()

    private struct GuildCollectionTarget {
        let item: ShoppingItem
        let isMaterial: Bool
    }

    private static let guildCollectionByTask: [String: [GuildCollectionTarget]] = {
        let rows = book.query("""
            select g.a,e.id,e.name,d.amount,exists (
                select 1 from json_each(e.fields) f where f.value->>0='分类' and f.value->>1='素材'
            )
            from edge g join entry q on q.id=g.a and q.kind='公会任务'
            join entry e on e.id=g.b and e.kind='物品'
            join relation_detail d using(a,b,label)
            where g.label='收集目标'
            """)
        var targets: [String: [GuildCollectionTarget]] = [:]
        for row in rows {
            guard let quantity = Int(row[3]), quantity > 0 else { continue }
            let item = ShoppingItem(id: row[1], name: row[2], quantity: quantity)
            targets[row[0], default: []].append(.init(item: item, isMaterial: row[4] == "1"))
        }
        return targets
    }()

    func guildMaterials(for tasks: [Row]? = nil) -> [ShoppingItem] {
        (tasks ?? rows[.guildTask, default: []]).flatMap {
            Self.guildCollectionByTask[$0.id, default: []].filter(\.isMaterial).map(\.item)
        }
    }

    func guildCollection(in taskIDs: [String], progress: GuildTaskSave.Progress?,
                         materialsOnly: Bool = false) -> [ShoppingItem] {
        taskIDs.flatMap { id -> [ShoppingItem] in
            guard progress?.claimed.contains(id) != true else { return [] }
            let targets = Self.guildCollectionByTask[id, default: []]
            guard let objective = progress?.objectives[id] else {
                return targets.filter { !materialsOnly || $0.isMaterial }.map(\.item)
            }
            guard objective.remaining > 0 else { return [] }
            return targets.filter { !materialsOnly || $0.isMaterial }.map { target in
                var item = target.item
                if targets.count == 1 { item.quantity = min(item.quantity, objective.remaining) }
                return item
            }
        }
    }

    private static let guildHuntsByTask: [String: ShoppingItem] = {
        let targets = book.query("""
            select g.a,g.b,m.name,q.name,coalesce((select f.value->>1 from json_each(q.fields) f
                where f.value->>0='完成要求' limit 1),'')
            from edge g join entry q on q.id=g.a join entry m on m.id=g.b
            where g.label='讨伐目标配置' order by g.a,g.b
            """)
        return Dictionary(grouping: targets, by: { $0[0] }).compactMapValues { options in
            guard let first = options.first, let rule = GuildTaskSave.hunts[first[0]] else { return nil }
            let objective = first[4].components(separatedBy: "\n").first ?? ""
            let name = objective.hasPrefix("消灭怪物: ")
                ? objective.dropFirst("消灭怪物: ".count).components(separatedBy: " x ").first ?? first[2]
                : first[2]
            return ShoppingItem(id: first[0], name: name, quantity: rule.quantity,
                                hunt: .init(configurations: options.map { $0[1] }, counter: rule.counter, taskTitle: first[3]))
        }
    }()

    func guildHunts(for tasks: [Row]? = nil, progress: GuildTaskSave.Progress?) -> [ShoppingItem] {
        guildHunts(in: (tasks ?? rows[.guildTask, default: []]).map(\.id), progress: progress)
    }

    func guildHunts(in taskIDs: [String], progress: GuildTaskSave.Progress?) -> [ShoppingItem] {
        taskIDs.compactMap { id in
            guard let hunt = Self.guildHuntsByTask[id], !hunt.isDone(in: progress) else { return nil }
            return hunt
        }
    }

    private static let monsterKillCounters: [Int] = {
        guard let url = Bundle.main.url(forResource: "monster-kill-counters", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Int].self, from: data)) ?? []
    }()

    func monsterHunt(_ entry: Entry, progress: GuildTaskSave.Progress?) -> ShoppingItem {
        let counters = Self.monsterKillCounters
        let displayed = monsterConfiguration(entry.id)?.ids ?? [entry.id]
        func counter(_ id: String) -> Int? {
            guard let row = Int(id.dropFirst("monster:".count)), counters.indices.contains(row), counters[row] >= 0 else { return nil }
            return counters[row]
        }
        let killCounter = counter(entry.id)
        var configurations = displayed
        var baseline: Int?
        if let killCounter, displayed.allSatisfy({ counter($0) == killCounter }) {
            let matching = monsterConfigurations(named: entry.name).flatMap(\.ids).filter { counter($0) == killCounter }
            let counterConfigurations = counters.indices.filter { counters[$0] == killCounter }.map { "monster:\($0)" }
            if Set(counterConfigurations).isSubset(of: Set(matching)) {
                configurations = matching
                baseline = progress?.kills(for: killCounter)
            }
        }
        return ShoppingItem(id: entry.id, name: entry.name, quantity: 1,
                            hunt: .init(configurations: configurations, counter: killCounter, baseline: baseline))
    }

    private static let guildTasksByReward: [GuildTaskFilter: Set<String>] = {
        let rewards = book.query("""
            select task.id,item.name,exists (
                select 1 from json_each(item.fields) field where field.value->>0='公会凭证'
            )
            from edge reward
            join entry task on task.id=reward.a and task.kind='公会任务'
            join entry item on item.id=reward.b and item.kind='物品'
            where reward.label='领取奖励'
            """)
        var tasks: [GuildTaskFilter: Set<String>] = [:]
        for reward in rewards {
            if reward[1].hasSuffix("百科") { tasks[.encyclopedia, default: []].insert(reward[0]) }
            if reward[1].hasSuffix("辞典") || reward[1].hasSuffix("词典") {
                tasks[.dictionary, default: []].insert(reward[0])
            }
            if reward[2] == "1" { tasks[.level, default: []].insert(reward[0]) }
        }
        return tasks
    }()

    func matchesQuickFilter(_ name: String, module: Module, id: String) -> Bool? {
        if module == .monsterDissection, let filter = DissectionFilter(rawValue: name), let info = dissection(id) {
            switch filter {
            case .rare: return info.hasRareSource
            case .onceOnly: return info.marks.contains(.onceOnly)
            case .rareLoot: return info.marks.contains(.purpleDrop) || info.marks.contains(.goldDrop)
            }
        }
        if name == Self.limitedEquipmentFilter, module == .weapon || module == .accessory {
            return Self.equipmentLimit(id) != nil
        }
        if module == .weapon, name == EquipmentSpecialEffects.filter {
            return EquipmentSpecialEffects.hidden[id] != nil
        }
        if module == .accessory, name == Self.accessoryGrowthFilter {
            return !Self.accessoryGrowthTags(id).isEmpty
        }
        if let mark = MarkFilter(rawValue: name) { return matchesMarkFilter(mark, module: module, id: id) }
        if module == .guildTask, let filter = GuildTaskFilter(rawValue: name) {
            return Self.guildTasksByReward[filter, default: []].contains(id)
        }
        return nil
    }

    private func matchesMarkFilter(_ filter: MarkFilter, module: Module, id: String) -> Bool {
        if module == .monster {
            let marks = monsterConfiguration(id)?.marks ?? []
            switch filter {
            case .onceOnly: return marks.contains(.onceOnly)
            case .purple: return marks.contains(.purpleDrop)
            case .gold: return marks.contains(.goldDrop)
            }
        }
        guard module == .material, let limit = Self.materialPlaythroughLimits[id] else { return false }
        switch filter {
        case .onceOnly: return false
        case .purple: return limit <= 2
        case .gold: return limit >= 3
        }
    }

    func results(_ module: Module, matching criteria: Criteria, progress: MaterialSaveProgress? = nil) -> [Row] {
        if module == .shop { return shopResults(criteria, progress: progress) }
        if module == .myEquipment {
            guard let progress else { return [] }
            return rows[module, default: []].filter { row in
                guard let id = row.savedEquipmentID, progress.ownedEquipment[id] != nil else { return false }
                return (criteria.filter.isEmpty || row.categoryFilters.contains(criteria.filter))
                    && (criteria.term.isEmpty || row.text.contains(criteria.term))
            }
        }
        if let (previous, results) = recentResults[module], previous == criteria { return results }
        let term = criteria.term
        let matches = rows[module, default: []].filter { row in
            guard term.isEmpty || row.text.contains(term) else { return false }
            if let active = criteria.activeGuildTasks, !active.contains(row.id) { return false }
            if module == .weapon, let color = criteria.weaponColor, Self.weaponNameColor(row.id) != color {
                return false
            }
            if module == .accessory, accessoryGuideOnly.contains(row.id) {
                return !term.isEmpty && criteria.filter.isEmpty && row.searchName == term
            }
            if let matches = matchesQuickFilter(criteria.filter, module: module, id: row.id) {
                return matches
            }
            switch criteria.filter {
            case "稀有怪": return row.caption == criteria.filter
            case "龙族": return dragons.contains(row.id)
            case "可捕获": return captures.contains(row.id)
            case "收藏": return criteria.favorites.contains(row.name)
            case "": return true
            default: return row.categoryFilters.contains(criteria.filter)
            }
        }
        let ranked: [Row]
        if module == .monsterDissection, criteria.dissectionSort != .name {
            ranked = matches.sorted { left, right in
                let leftScore = dissectionsByID[left.id]?.score(criteria.dissectionSort) ?? 0
                let rightScore = dissectionsByID[right.id]?.score(criteria.dissectionSort) ?? 0
                if leftScore != rightScore { return leftScore > rightScore }
                let order = left.name.localizedStandardCompare(right.name)
                return order == .orderedSame ? left.id < right.id : order == .orderedAscending
            }
        } else {
            ranked = term.isEmpty || module == .career || module == .guildTask ? matches : matches.sorted {
                rank($0.searchName, for: term) < rank($1.searchName, for: term)
            }
        }
        var seen = Set<String>()
        let results = module == .monster ? ranked.filter { seen.insert($0.name).inserted } : ranked
        recentResults[module] = (criteria, results)
        return results
    }

    private func shopResults(_ criteria: Criteria, progress: MaterialSaveProgress?) -> [Row] {
        let onlyPurchasable = criteria.filter == ShopDirectory.purchasableFilter
        return rows[.shop, default: []].filter { row in
            guard !row.shopCity.isEmpty else { return false }
            let term = criteria.term
            let matchesShop = term.isEmpty || row.text.contains(term)
            let offers = ShopDirectory.offersByShop[row.id, default: []]
            if onlyPurchasable {
                return offers.contains { (matchesShop || $0.matches(term)) && $0.canPurchase(in: progress) }
            }
            return matchesShop || offers.contains { $0.matches(term) }
        }.sorted { lhs, rhs in
            let left = lhs.shopCity
            let right = rhs.shopCity
            if left == right { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            return left.localizedStandardCompare(right) == .orderedAscending
        }
    }

    func homeResults(matching query: String) -> [(module: Module, row: Row)] {
        let criteria = Criteria(query: query, filter: "", favorites: [])
        guard !criteria.term.isEmpty else { return [] }

        // Weapon names already appear in the equipment results.
        let matches = Module.allCases.filter { $0 != .weaponTree && $0 != .myEquipment }.flatMap { module in
            results(module, matching: criteria).prefix(8).map { (module: module, row: $0) }
        }
        return Array(matches.sorted {
            rank($0.row.searchName, for: criteria.term) < rank($1.row.searchName, for: criteria.term)
        }.prefix(8))
    }

    private func rank(_ name: String, for term: String) -> Int {
        if name == term { return 0 }
        return name.hasPrefix(term) ? 1 : 2
    }

    private static func isOrderedBefore(_ left: Entry, _ right: Entry) -> Bool {
        if left.kind == "公会任务", right.kind == "公会任务" {
            let guildOrder = left.value("所属公会").localizedStandardCompare(right.value("所属公会"))
            if guildOrder != .orderedSame { return guildOrder == .orderedAscending }

            let numberOrder = left.value("任务编号").localizedStandardCompare(right.value("任务编号"))
            if numberOrder != .orderedSame { return numberOrder == .orderedAscending }
        }
        if left.kind == "常规职业" || right.kind == "常规职业" {
            let leftTier = Int(left.value("阶位")) ?? 0
            let rightTier = Int(right.value("阶位")) ?? 0
            if leftTier != rightTier { return leftTier > rightTier }
        }
        let leftName = title(left)
        let rightName = title(right)
        if leftName == rightName {
            if left.kind == "怪物" { return (Int(left.number) ?? 0) < (Int(right.number) ?? 0) }
            if left.edition != right.edition { return left.edition == "重制版解析" }
            return left.id < right.id
        }
        return leftName.localizedStandardCompare(rightName) == .orderedAscending
    }

    static func caption(_ entry: Entry) -> String {
        if let game = accessoryPairs[entry.id], game.name != entry.name {
            return combined(entry.value("类别"), entry.name)
        }
        if entry.equipmentFamily == "武器" {
            return combined(entry.value("种类"), entry.value("类型"))
        }
        if entry.equipmentFamily == "盾牌" {
            return combined("盾牌", entry.value("尺寸"))
        }
        switch entry.kind {
        case "怪物": return entry.value("怪物类型")
        case "物品" where entry.value("分类") == "捕获物": return entry.value("出售获得交易点")
        case "子地图": return entry.value("所属地区")
        case "商店": return MaterialProgressRules.shopDistricts(entry.id)
        case "常规职业": return combined(entry.value("类别"), "第" + entry.value("阶位") + "阶")
        case "固定职业": return "固定职业"
        case "公会任务": return combined(
            [entry.value("所属公会"), entry.value("任务编号")].filter { !$0.isEmpty }.joined(separator: " "),
            entry.value("分类")
        )
        default: return combined(entry.value("种类"), entry.value("类别"))
        }
    }

    static func title(_ entry: Entry) -> String {
        if let game = accessoryPairs[entry.id] { return game.name }
        guard entry.kind == "公会任务",
              let separator = entry.name.range(of: " · ") else { return entry.name }
        return String(entry.name[separator.upperBound...])
    }
}

func combined(_ fields: String...) -> String {
    fields.filter { !$0.isEmpty }.joined(separator: " · ")
}
