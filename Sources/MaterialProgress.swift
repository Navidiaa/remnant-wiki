import SwiftUI

extension EnvironmentValues {
    @Entry var materialSaveProgress: MaterialSaveProgress? = nil
    @Entry var latestMaterialInventory: [UInt32: Int]? = nil
    @Entry var latestAccessoryRequestMembers: [AccessoryRequests.Member] = []
}

enum MaterialStock {
    static let idsByName: [String: String] = Dictionary(grouping: book.query("""
        select e.name,e.id from entry e join json_each(e.fields) f
        where e.kind='物品' and f.value->>0='分类' and f.value->>1='素材'
        """), by: { $0[0] }).compactMapValues { matches in
            matches.count == 1 ? matches.first?[1] : nil
        }

    static func suffix(item id: String?, inventory: [UInt32: Int]?) -> String {
        guard let inventory, let id, id.hasPrefix("item:"),
              let key = UInt32(id.dropFirst("item:".count)), key >> 16 == 0x8a,
              let count = inventory[key], count > 0 else { return "" }
        return " (\(count))"
    }
}

struct ReferenceItemTitle: View {
    let title: String
    let id: String?
    var fallback: Color = Palette.ink
    @Environment(\.latestMaterialInventory) private var inventory

    var body: some View {
        let title = EquipmentSpecialEffects.markedName(title, id: id)
        Palette.referenceTitle(title + MaterialStock.suffix(item: id, inventory: inventory), id: id, fallback: fallback)
    }
}

struct MaterialProgressRules {
    struct Drop: Hashable, Sendable {
        let item: String
        let monster: String
        let method: String
    }

    enum LockReason: CaseIterable, Hashable {
        case dropBook, story, map, gathering, battleKey, spentSource, guildReward, craftingBook, shopQuest, shopClosed, tradePoints
        case dependency, equipmentDismantleOnly, unknownSource

        var title: String {
            switch self {
            case .dropBook: "缺少对应的辞典或百科"
            case .story: "主线未解锁"
            case .map: "产出地区未解锁"
            case .gathering: "采集条件未满足"
            case .battleKey: "缺少触发战斗的关键道具"
            case .spentSource: "一次性来源已用完"
            case .guildReward: "公会奖励领取条件未满足"
            case .craftingBook: "缺少改造之卷"
            case .shopQuest: "商店的开放条件未满足"
            case .shopClosed: "商店已随主线关闭"
            case .tradePoints: "需要商店交易点解锁"
            case .dependency: "制作与拆解缺少可用的起点"
            case .equipmentDismantleOnly: "素材仅收录了装备拆解来源"
            case .unknownSource: "部分前置素材来源未确认"
            }
        }
    }

    private struct Path {
        let map: String
        let marker: String
        let minimum: Int
        let requiresTradePoints: Bool
        var drop: Drop? = nil
        var rewardTask: String? = nil
    }

    private struct ShopStock: Decodable {
        struct Shop: Decodable {
            let cities: [String]
            let minimum: [String: Int]
        }
        let shops: [String: Shop]
        let milestones: [String: String]
    }

    private static let shopStock: ShopStock? = {
        guard let url = Bundle.main.url(forResource: "shop-stock", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(ShopStock.self, from: data)
    }()

    struct ShopAccess: Decodable {
        let sites: [ShopSite]
        let questID: String?
        let condition: String?
    }

    struct ShopSite: Decodable {
        let map: String
        let minimumStory: Int?
        let beforeStory: Int?
        fileprivate let tests: [ScriptTest]?
    }

    static let shopAccess: [String: ShopAccess] = {
        guard let url = Bundle.main.url(forResource: "shop-access", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: ShopAccess].self, from: data)) ?? [:]
    }()

    static func shopDistricts(_ shop: String) -> String {
        let districts = shopAccess[shop]?.sites.compactMap { book.get("map:" + $0.map)?.name } ?? []
        return districts.reduce(into: [String]()) { names, district in
            if !district.isEmpty && !names.contains(district) { names.append(district) }
        }.joined(separator: " / ")
    }

    static func shopAccessDescription(shop: String, city: String) -> String {
        let place = shopDistricts(shop)
        if let condition = shopAccess[shop]?.condition { return combined(place, condition) }
        return place.isEmpty ? (city.isEmpty ? "" : "需可进入" + city) : "需可进入" + place
    }

    static func shopStoryMilestone(_ threshold: Int) -> String? {
        shopStock?.milestones[String(threshold)]
    }

    static func shopCondition(shop: String, items: [String]) -> String {
        guard let minimum = shopMinimum(shop: shop, items: items), minimum > 0 else { return "" }
        if let milestone = shopStoryMilestone(minimum) {
            return "\(milestone)上架"
        }
        return "推进主线后上架"
    }

    private static func shopMinimum(shop: String, items: [String]) -> Int? {
        guard let stock = shopStock?.shops[shop], !items.isEmpty else { return nil }
        // A linked equipment form with unknown stock must remain a possible source.
        let minimums = items.compactMap { stock.minimum[$0] }
        return minimums.count == items.count ? minimums.min() : nil
    }

    struct ScriptTest: Decodable, Sendable {
        enum Operation: String, Decodable, Sendable {
            case equal = "==", unequal = "!=", atLeast = ">=", atMost = "<=", greater = ">", less = "<"
        }

        let kind: String
        let bank: Int
        let index: Int
        let operation: Operation
        let expected: Int

        init(from decoder: Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            kind = try fields.decode(String.self)
            bank = try fields.decode(Int.self)
            index = try fields.decode(Int.self)
            operation = try fields.decode(Operation.self)
            expected = try fields.decode(Int.self)
        }

        func fails(_ flags: SaveScriptFlags) -> Bool {
            guard let value = flags.value(bit: kind == "bit", bank: bank, index: index) else { return false }
            switch operation {
            case .equal: return value != expected
            case .unequal: return value == expected
            case .atLeast: return value < expected
            case .atMost: return value > expected
            case .greater: return value <= expected
            case .less: return value >= expected
            }
        }
    }

    private static let gatheringGates: [String: [String: [[ScriptTest]]]] = {
        guard let url = Bundle.main.url(forResource: "gathering-gates", withExtension: "json", subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [String: [[ScriptTest]]]].self, from: data)) ?? [:]
    }()

    static let mapPassageNotes = [
        "RBC_0102": "西侧通路在接取「凯特与拉贡」时开启。",
        "RBC_0301": "回廊层通路可在接取「勇武与忠义」时开启。",
        "RBC_0401": "从「凯特与拉贡」打开的中枢层西侧通路前往地下层。",
        "GAS_0201": "「贸易路线」会打开这条通路，洞内机关也能切换通行状态。",
        "GAS_0301": "「当花开时」会打开这条通路，桥机关也能切换通行状态。",
        "UMD_0103": "接取「过去之声」时会开放中央区划通往西部的入口。",
        "UMD_0104": "要经过西部区划。接取「过去之声」时会开放西部通路。",
        "DLD_0101": "「注定之人」会开启楼层通路。部分电梯和武器配方 49 的采集点会检查开放状态。",
        "BND_0101": "「助手见习」的后续阶段会分两批开放采集点。",
        "NUD_0101": "右侧第一间房的手摇梯通向大规模矿脉层。接取「憎恶的尽头」或「幻惑之门与冥胎之剑」时可以开启这条路线。",
        "NUD_0201": "最深处的封印门有独立的剧情判断，包含「马歇尔的石板」的进行状态。",
        "NUD_0401": "从大坑道右侧第一间房乘手摇梯到达。「憎恶的尽头」和「幻惑之门与冥胎之剑」都能开启这条路线。",
        "NUD_0402": "从大规模矿脉层前往。进行「幻惑之门与冥胎之剑」时，内部的升降机有任务分支。",
        "BHK_0102": "部分通路可在「盛开的花朵,歌唱的小鸟」的事件或巴特罗萨酒馆对话中开放。",
        "NWD_0101": "内部机关可随「奴隶贩子」和「UFO!?」的进度开放。",
        "NWD_0103": "中央取水廊有多组独立的通路，「UFO!?」会设置其中的开放状态。"
    ]

    private let dropMinimum: [Drop: Int]
    private let dropBooks: [Drop: Set<UInt32>]
    private let sources: [String: [Path]]
    private let dropMaps: [String: Set<String>]
    private let recipeInputs: [String: Set<String>]
    private let recipeRequirements: [String: Set<String>]
    private let craftingBookIDs: Set<String>
    private let equipmentRecipes: [String: Set<String>]
    private let acquisitionInputs: [String: Set<String>]
    private let productionRecipes: Set<String>
    private let equipmentDismantleProducts: Set<String>
    private let availabilityCache = NSCache<NSUUID, Availability>()

    private struct AcquisitionRoute {
        var inputs: Set<String> = []
        var gates: Set<LockReason> = []
    }

    private final class Availability: NSObject {
        let reasons: [String: Set<LockReason>]

        init(reasons: [String: Set<LockReason>]) {
            self.reasons = reasons
        }
    }

    private static func acquisition(_ item: String) -> String { "acquire|" + item }
    private static func bookRequirement(_ item: String) -> String { "required|" + item }

    static let bundled = Self(database: book)

    init(database: Library) {
        let questRewards = Array(WalkthroughContent.rewardQuestsByItem.keys)
        let encodedRewards = (try? JSONEncoder().encode(questRewards)) ?? Data("[]".utf8)
        let rows = database.query("""
            with recursive prerequisites(task, prerequisite) as (
                select a,a from edge where label='主线开放条件'
                union
                select p.task,e.b from prerequisites p join edge e on e.a=p.prerequisite
                where e.label='前置凭证任务'
            ), tasks(id, minimum) as (
                select p.task,max(cast(substr(e.b,length('story:scenario-0-')+1) as integer))
                from prerequisites p join edge e on e.a=p.prerequisite and e.label='主线开放条件'
                where e.b glob 'story:scenario-0-[0-9]*' group by p.task
            ), rewards(item, minimum, task) as (
                select e.b,t.minimum,t.id from tasks t join edge e on e.a=t.id and e.label='领取奖励'
            ), alternatePaths(item, map, seller, trade) as (
                select e.b,case
                    when l.b glob 'map:*' then substr(l.b,5)
                    when l.b glob 'area:*' then substr(l.b,6)
                    else ''
                end, case when e.label in ('普通商品','交易解锁商品') then e.a else '' end,
                case when e.label='交易解锁商品' then 'trade' else '' end
                from edge e
                left join edge l on l.a=e.a and (
                    (e.label='宝箱奖励' and l.label='宝箱位置') or
                    (e.label in ('普通商品','交易解锁商品') and l.label='所在城市')
                )
                where e.label in ('普通商品','交易解锁商品','宝箱奖励')
                union select e.id,'','','' from entry e where e.name in (select value from json_each(?))
            ), alternatives(item) as (
                select distinct item from alternatePaths
                union select b from edge where label in ('捕获物分解','获得物品')
            ), rewardMinimum(item, minimum) as (
                select r.item,min(r.minimum) from rewards r group by r.item
            ), requiredItems(item, minimum) as (
                select r.item,r.minimum from rewardMinimum r
                where not exists (select 1 from alternatives a where a.item=r.item)
                  and not exists (select 1 from item_source s where s.item=r.item)
            ), dropBooks(item, monster, method, book) as (
                select distinct s.item,s.target,s.method,b.id
                from item_source s
                join edge e on e.a=s.target and e.label='追加掉落需要持有'
                join entry b on b.id=e.b and b.name=s.note
                where s.method in ('追加1','追加2')
                    and (b.name like '%辞典' or b.name like '%词典' or b.name like '%百科')
            ), dropGates(item, monster, method, minimum) as (
                select b.item,b.monster,b.method,min(r.minimum)
                from dropBooks b join requiredItems r on r.item=b.book
                group by b.item,b.monster,b.method
            ), outputs(item, recipe) as (
                select e.b,e.a from edge e join entry r on r.id=e.a and r.kind='配方'
                where e.label='获得物品' and not exists (
                    select 1 from json_each(r.fields) f
                    where f.value->>0='配方范围' and f.value->>1='自动专用'
                )
            ), equipmentPaths(item, recipe) as (
                select item,recipe from outputs
                union
                select e.a,o.recipe from edge e join outputs o on o.item=e.b
                where e.label='重制版同形态资料' and e.a glob 'guide:武器图鉴:*'
                union
                select e.b,o.recipe from edge e join outputs o on o.item=e.a
                where e.label='重制版同形态资料' and e.b glob 'guide:武器图鉴:*'
            ), preferredRecipes(item, recipe) as (
                -- Prefer direct crafting. Equipment with only upgrade recipes use their earliest upgrade.
                select p.item,p.recipe from equipmentPaths p
                where p.recipe glob 'recipe:create:*' or not exists (
                    select 1 from equipmentPaths c where c.item=p.item and c.recipe glob 'recipe:create:*'
                )
            )
            select 'drop',item,monster,method,minimum,'' from dropGates where minimum>0
            union all
            select 'dropBook',item,monster,method,cast(substr(book,6) as integer),'' from dropBooks
            union all
            select distinct 'dropSource',s.item,s.target,s.method,0,coalesce(p.map,'')
            from item_source s left join spawn p on p.config=s.target
            where s.target glob 'monster:*'
            union all
            select distinct 'source',s.item,s.marker,'',0,s.map from item_source s
            where s.target not glob 'monster:*'
            union all select 'rewardSource',item,task,'',minimum,'' from rewards
            union all select 'source',item,seller,trade,0,map from alternatePaths
            union all select distinct 'map',config,'','',0,map from spawn
            union all
            select case e.label when '需持有贵重物品' then 'required' else 'input' end,
                   e.a,e.b,'',0,'' from edge e join entry r on r.id=e.a and r.kind='配方'
            where e.label in ('消耗材料','强化前装备','需持有贵重物品')
            union all select 'output',item,recipe,'',0,'' from preferredRecipes
            union all select 'produce',item,recipe,'',0,'' from equipmentPaths
            union all select 'dismantle',b,a,'',0,'' from edge where label='捕获物分解'
            union all select distinct 'equipmentDismantleProduct',b,'','',0,'' from edge where label='装备拆解'
            """, [String(decoding: encodedRewards, as: UTF8.self)])
        var drops: [Drop: Int] = [:]
        var books: [Drop: Set<UInt32>] = [:]
        var paths: [String: [Path]] = [:]
        var monsterMaps: [String: Set<String>] = [:]
        var inputs: [String: Set<String>] = [:]
        var required: [String: Set<String>] = [:]
        var outputRecipes: [String: Set<String>] = [:]
        var acquisition: [String: Set<String>] = [:]
        var production: Set<String> = []
        var dismantleProducts: Set<String> = []
        for row in rows {
            guard let minimum = Int(row[4]) else { continue }
            switch row[0] {
            case "drop": drops[Drop(item: row[1], monster: row[2], method: row[3])] = minimum
            case "dropBook":
                if let id = UInt32(exactly: minimum), id > 0 {
                    books[Drop(item: row[1], monster: row[2], method: row[3]), default: []].insert(id)
                }
            case "dropSource":
                let drop = Drop(item: row[1], monster: row[2], method: row[3])
                paths[row[1], default: []].append(Path(map: row[5], marker: "", minimum: 0,
                                                       requiresTradePoints: false, drop: drop))
            case "source", "rewardSource": paths[row[1], default: []].append(
                Path(map: row[5], marker: row[0] == "rewardSource" ? "" : row[2], minimum: minimum,
                     requiresTradePoints: row[3] == "trade", rewardTask: row[0] == "rewardSource" ? row[2] : nil))
            case "map": monsterMaps[row[1], default: []].insert(row[5])
            case "input": inputs[row[1], default: []].insert(row[2])
            case "required": required[row[1], default: []].insert(row[2])
            case "output": outputRecipes[row[1], default: []].insert(row[2])
            case "produce":
                acquisition[row[1], default: []].insert(row[2])
                production.insert(row[2])
            case "dismantle": acquisition[row[1], default: []].insert(row[2])
            case "equipmentDismantleProduct": dismantleProducts.insert(row[1])
            default: break
            }
        }
        dropMinimum = drops
        dropBooks = books
        sources = paths
        dropMaps = monsterMaps
        recipeInputs = inputs
        recipeRequirements = required
        craftingBookIDs = Set(required.values.flatMap { $0 })
        equipmentRecipes = outputRecipes
        acquisitionInputs = acquisition
        productionRecipes = production
        equipmentDismantleProducts = dismantleProducts
        availabilityCache.countLimit = 3
    }

    func locks(item: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        availability(progress).reasons[item, default: []]
    }

    func locks(acquiring item: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        availability(progress).reasons[Self.acquisition(item), default: []]
    }

    func directAcquisition(of item: String, progress: MaterialSaveProgress?) -> (available: Bool, books: Set<UInt32>) {
        var books = Set<UInt32>()
        for path in sources[item, default: []] where path.rewardTask == nil {
            let required = path.drop.flatMap { dropBooks[$0] } ?? []
            if let progress {
                let locks = pathLocks(path, item: item, progress: progress)
                if locks.isEmpty, required.isEmpty || progress.inventory != nil { return (true, []) }
            } else if required.isEmpty && !path.requiresTradePoints { return (true, []) }
            books.formUnion(required)
        }
        return (false, books)
    }

    private func pathLocks(_ path: Path, item: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        var gates = path.marker.hasPrefix("shop:")
            ? shopAccessLocks(path.marker, fallbackMaps: [path.map], progress: progress)
            : locks(source: item, map: path.map, markers: [path.marker], progress: progress)
        let shopMinimum = path.requiresTradePoints ? 0 : Self.shopStock?.shops[path.marker]?.minimum[item] ?? 0
        if below(max(path.minimum, shopMinimum), progress) { gates.insert(.story) }
        if let task = path.rewardTask {
            if progress.guildTasks?.claimed.contains(task) == true { gates.insert(.spentSource) }
            else if progress.guildTasks?.locked.contains(task) == true && !gates.contains(.story) { gates.insert(.guildReward) }
        }
        if let drop = path.drop {
            gates.formUnion(dropBookLocks(drop, progress: progress))
            gates.formUnion(battleLocks(map: path.map, progress: progress))
        }
        if path.requiresTradePoints { gates.insert(.tradePoints) }
        return gates
    }

    private func availability(_ progress: MaterialSaveProgress) -> Availability {
        let key = progress.snapshotID as NSUUID
        if let cached = availabilityCache.object(forKey: key) { return cached }
        let stock = progress.craftingInventory ?? [:]
        var graph: [String: [AcquisitionRoute]] = [:]
        var unknown: Set<String> = []
        var items = Set(sources.keys).union(acquisitionInputs.keys)
        for item in items {
            let node = Self.acquisition(item)
            for path in sources[item, default: []] {
                graph[node, default: []].append(AcquisitionRoute(gates: pathLocks(path, item: item, progress: progress)))
            }
            for input in acquisitionInputs[item, default: []] {
                graph[node, default: []].append(AcquisitionRoute(inputs: [input]))
            }
        }
        items.formUnion(equipmentDismantleProducts)
        items.formUnion(acquisitionInputs.values.flatMap { $0 }.filter { !productionRecipes.contains($0) })
        for recipe in productionRecipes {
            var inputs = recipeInputs[recipe, default: []]
            items.formUnion(inputs)
            for requirement in recipeRequirements[recipe, default: []] {
                let node = Self.bookRequirement(requirement)
                inputs.insert(node)
                if let inventory = progress.inventory, let id = UInt32(requirement.dropFirst("item:".count)) {
                    graph[node] = [AcquisitionRoute(gates: inventory[id, default: 0] > 0 ? [] : [.craftingBook])]
                } else {
                    unknown.insert(node)
                }
            }
            graph[recipe] = [AcquisitionRoute(inputs: inputs)]
        }
        for item in items {
            let node = Self.acquisition(item)
            graph[item, default: []].append(AcquisitionRoute(inputs: [node]))
            if let id = UInt32(item.dropFirst("item:".count)), stock[id, default: 0] > 0 {
                graph[item, default: []].append(AcquisitionRoute())
            }
            if graph[node] == nil {
                if equipmentDismantleProducts.contains(item) {
                    graph[node] = [AcquisitionRoute(gates: [.equipmentDismantleOnly])]
                } else {
                    unknown.insert(node)
                }
            }
        }
        let result = Availability(reasons: Self.resolve(graph: graph, unknown: unknown))
        availabilityCache.setObject(result, forKey: key)
        return result
    }

    private static func resolve(graph: [String: [AcquisitionRoute]], unknown: Set<String>) -> [String: Set<LockReason>] {
        func reachable(from seeds: Set<String>, allowingTrade: Bool) -> Set<String> {
            var reached = seeds
            var queue = Array(seeds)
            var remaining: [(output: String, count: Int)] = []
            var dependents: [String: [Int]] = [:]
            for (output, routes) in graph {
                for route in routes where route.gates.isEmpty || (allowingTrade && route.gates == [.tradePoints]) {
                    if route.inputs.isEmpty {
                        if reached.insert(output).inserted { queue.append(output) }
                    } else {
                        for input in route.inputs { dependents[input, default: []].append(remaining.count) }
                        remaining.append((output, route.inputs.count))
                    }
                }
            }
            while let input = queue.popLast() {
                for index in dependents[input, default: []] {
                    remaining[index].count -= 1
                    let route = remaining[index]
                    if route.count == 0, reached.insert(route.output).inserted { queue.append(route.output) }
                }
            }
            return reached
        }
        let open = reachable(from: [], allowingTrade: false)
        let trade = reachable(from: [], allowingTrade: true)
        let possible = reachable(from: unknown, allowingTrade: true)
        let blocked = graph.filter { !possible.contains($0.key) }
        var reasons: [String: Set<LockReason>] = [:]
        // Reasons only grow. A map lock survives alternatives only if every route has one.
        var changed = true
        while changed {
            changed = false
            for (output, routes) in blocked {
                var combined: Set<LockReason> = []
                var allMapsLocked = !routes.isEmpty
                for route in routes {
                    let inherited = route.inputs.reduce(into: route.gates) { $0.formUnion(reasons[$1, default: []]) }
                    combined.formUnion(inherited)
                    allMapsLocked = allMapsLocked && inherited.contains(.map)
                }
                if !allMapsLocked { combined.remove(.map) }
                if combined != reasons[output, default: []] {
                    reasons[output] = combined
                    changed = true
                }
            }
        }
        for output in blocked.keys where reasons[output] == nil { reasons[output] = [.dependency] }
        for output in trade.subtracting(open) { reasons[output] = [.tradePoints] }
        for output in possible.subtracting(trade) { reasons[output] = [.unknownSource] }
        return reasons
    }

    func locks(source item: String, map: String, markers: some Collection<String>,
               progress: MaterialSaveProgress) -> Set<LockReason> {
        let index = WikiMapIndex.shared
        if markers.isEmpty {
            return index.codes(for: map).allSatisfy(progress.maps.isLocked) ? [.map] : []
        }
        var blocked: Set<LockReason> = []
        for marker in markers {
            for code in index.codes(for: map, marker: marker) {
                let mapLocked = progress.maps.isLocked(code)
                let gatheringLocked = isGatheringLocked(item: item, map: code, marker: marker, progress: progress)
                if !mapLocked && !gatheringLocked { return [] }
                if mapLocked { blocked.insert(.map) }
                if gatheringLocked { blocked.insert(.gathering) }
            }
        }
        return blocked
    }

    func locks(shop: String, items: [String], progress: MaterialSaveProgress) -> Set<LockReason> {
        var reasons = shopAccessLocks(shop, fallbackMaps: Self.shopStock?.shops[shop]?.cities ?? [], progress: progress)
        if below(Self.shopMinimum(shop: shop, items: items), progress) { reasons.insert(.story) }
        return reasons
    }

    func confirmedPurchaseMap(item: String, shop: String, requiresTradePoints: Bool,
                              progress: MaterialSaveProgress) -> String? {
        if !requiresTradePoints {
            guard let minimum = Self.shopMinimum(shop: shop, items: [item]),
                  minimum == 0 || progress.story.map({ $0 >= minimum }) == true else { return nil }
        }
        return Self.shopAccess[shop]?.sites.first { site in
            progress.maps.hasZoneAccessRecord(site.map)
                && (progress.story != nil || (site.minimumStory == nil && site.beforeStory == nil))
                && shopSiteLocks(site, progress: progress).isEmpty
        }?.map
    }

    private func shopSiteLocks(_ site: ShopSite, progress: MaterialSaveProgress) -> Set<LockReason> {
        var reasons: Set<LockReason> = []
        if progress.maps.isLocked(site.map) { reasons.insert(.map) }
        if below(site.minimumStory, progress) { reasons.insert(.story) }
        if let story = progress.story, let limit = site.beforeStory, story >= limit { reasons.insert(.shopClosed) }
        if site.tests?.contains(where: { $0.fails(progress.flags) }) == true { reasons.insert(.shopQuest) }
        return reasons
    }

    private func shopAccessLocks(_ shop: String, fallbackMaps: [String],
                                 progress: MaterialSaveProgress) -> Set<LockReason> {
        guard let sites = Self.shopAccess[shop]?.sites, !sites.isEmpty else {
            return !fallbackMaps.isEmpty && fallbackMaps.allSatisfy(progress.maps.isLocked) ? [.map] : []
        }
        func storyEnded(_ site: ShopSite) -> Bool {
            guard let story = progress.story, let limit = site.beforeStory else { return false }
            return story >= limit
        }
        let phaseSites = sites.filter { !below($0.minimumStory, progress) && !storyEnded($0) }
        let relevantSites = phaseSites.isEmpty ? sites : phaseSites
        let observedSites = relevantSites.filter { progress.maps.hasZoneAccessRecord($0.map) }
        var reasons: Set<LockReason> = []
        var allMapsLocked = true
        for site in observedSites.isEmpty ? relevantSites : observedSites {
            let siteLocks = shopSiteLocks(site, progress: progress)
            guard !siteLocks.isEmpty else { return [] }
            reasons.formUnion(siteLocks)
            allMapsLocked = allMapsLocked && siteLocks.contains(.map)
        }
        if !allMapsLocked { reasons.remove(.map) }
        return reasons
    }

    private func isGatheringLocked(item: String, map: String, marker: String, progress: MaterialSaveProgress) -> Bool {
        guard marker.hasPrefix("dig:"), let options = Self.gatheringGates[map + "/" + marker]?[item] else { return false }
        return options.allSatisfy { tests in tests.contains { $0.fails(progress.flags) } }
    }

    func locks(drop: Drop, progress: MaterialSaveProgress) -> Set<LockReason> {
        var reasons = dropBookLocks(drop, progress: progress)
        if let maps = dropMaps[drop.monster], !maps.isEmpty {
            let paths = maps.map { map -> Set<LockReason> in
                var gates = battleLocks(map: map, progress: progress)
                if progress.maps.isLocked(map) { gates.insert(.map) }
                return gates
            }
            if !paths.contains(where: \.isEmpty) {
                let combined = paths.reduce(into: Set<LockReason>()) { $0.formUnion($1) }
                reasons.formUnion(combined)
                if !paths.allSatisfy({ $0.contains(.map) }) { reasons.remove(.map) }
            }
        }
        return reasons
    }

    func locks(drops: Set<Drop>, progress: MaterialSaveProgress) -> Set<LockReason> {
        let paths = drops.map { locks(drop: $0, progress: progress) }
        guard !paths.isEmpty, !paths.contains(where: \.isEmpty) else { return [] }
        var reasons = paths.reduce(into: Set<LockReason>()) { $0.formUnion($1) }
        if !paths.allSatisfy({ $0.contains(.map) }) { reasons.remove(.map) }
        return reasons
    }

    func battleLocks(map: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        // All four waves share this Darken Forest challenge and its guild objective.
        guard map == "DKF_0A06" else { return [] }
        if progress.guildTasks?.objectives["task:chaos:64"]?.remaining == 0 { return [.spentSource] }
        var reasons: Set<LockReason> = []
        if below(6400, progress) { reasons.insert(.story) }
        if let inventory = progress.inventory, inventory[8913072, default: 0] == 0 {
            reasons.insert(.battleKey)
        }
        return reasons
    }

    private func dropBookLocks(_ drop: Drop, progress: MaterialSaveProgress) -> Set<LockReason> {
        if let inventory = progress.inventory, let books = dropBooks[drop] {
            return books.allSatisfy { inventory[$0, default: 0] == 0 } ? [.dropBook] : []
        }
        return below(dropMinimum[drop], progress) ? [.story] : []
    }

    func isMissingDropBook(for drops: Set<Drop>, progress: MaterialSaveProgress) -> Bool {
        !drops.isEmpty && drops.allSatisfy { dropBookLocks($0, progress: progress).contains(.dropBook) }
    }

    func isMissingDropBook(for item: String, drops: Set<Drop> = [], progress: MaterialSaveProgress) -> Bool {
        isMissingDropBook(for: drops, progress: progress) || locks(acquiring: item, progress: progress).contains(.dropBook)
    }

    func locks(materials: some Sequence<String>, requirements: some Sequence<String>,
               progress: MaterialSaveProgress) -> Set<LockReason> {
        var reasons: Set<LockReason> = []
        for item in materials { reasons.formUnion(locks(item: item, progress: progress)) }
        for item in requirements {
            if craftingBookIDs.contains(item), let inventory = progress.inventory,
               let id = UInt32(item.dropFirst("item:".count)) {
                if inventory[id, default: 0] == 0 { reasons.insert(.craftingBook) }
            } else if !craftingBookIDs.contains(item) {
                reasons.formUnion(locks(item: item, progress: progress))
            }
        }
        return reasons
    }

    func locks(recipe: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        if productionRecipes.contains(recipe) { return availability(progress).reasons[recipe, default: []] }
        return locks(materials: recipeInputs[recipe, default: []],
                     requirements: recipeRequirements[recipe, default: []], progress: progress)
    }

    func locks(equipment: String, progress: MaterialSaveProgress) -> Set<LockReason> {
        let recipes = equipmentRecipes[equipment, default: []]
        guard !recipes.isEmpty else { return [] }
        var reasons: Set<LockReason> = []
        var allMapsLocked = true
        for recipe in recipes {
            let recipeReasons = locks(recipe: recipe, progress: progress)
            guard !recipeReasons.isEmpty else { return [] }
            reasons.formUnion(recipeReasons)
            allMapsLocked = allMapsLocked && recipeReasons.contains(.map)
        }
        if reasons.contains(.unknownSource) { return [.unknownSource] }
        if !allMapsLocked { reasons.remove(.map) }
        if reasons.isEmpty { reasons.insert(.dependency) }
        return reasons
    }

    private func below(_ minimum: Int?, _ progress: MaterialSaveProgress) -> Bool {
        guard let minimum, let story = progress.story else { return false }
        return story < minimum
    }
}

struct MaterialProgressBadge: View {
    private typealias LockReason = MaterialProgressRules.LockReason

    private enum Subject {
        case item(String)
        case shoppingItem(String, Set<MaterialProgressRules.Drop>)
        case dropBooks(Set<MaterialProgressRules.Drop>)
        case drop(MaterialProgressRules.Drop)
        case drops(Set<MaterialProgressRules.Drop>)
        case recipe(String)
        case equipment(String)
        case materials([String], [String])
        case maps([String])
        case source(String, String, [String])
        case shop(String, [String], requiresTradePoints: Bool)
        case evaluated(Set<LockReason>)
    }

    private let subject: Subject
    private var singleLockPerColor = false
    @Environment(\.materialSaveProgress) private var progress

    init(item: String, singleLockPerColor: Bool = false) {
        subject = .item(item)
        self.singleLockPerColor = singleLockPerColor
    }
    init(shoppingItem: String, drops: Set<MaterialProgressRules.Drop> = []) {
        subject = .shoppingItem(shoppingItem, drops)
        singleLockPerColor = true
    }
    init(dropBooks: Set<MaterialProgressRules.Drop>) { subject = .dropBooks(dropBooks) }
    init(drop: MaterialProgressRules.Drop) { subject = .drop(drop) }
    init(drops: Set<MaterialProgressRules.Drop>) {
        subject = .drops(drops)
        singleLockPerColor = true
    }
    init(recipe: String) { subject = .recipe(recipe) }
    init(equipment: String) { subject = .equipment(equipment) }
    init(materials: [String], requirements: [String] = [], singleLockPerColor: Bool = false) {
        subject = .materials(materials, requirements)
        self.singleLockPerColor = singleLockPerColor
    }
    init(map: String) { subject = .maps(WikiMapIndex.shared.codes(for: map)) }
    init(maps: [String]) { subject = .maps(maps) }
    init(source item: String, map: String, markers: some Collection<String>) {
        subject = .source(item, map, Array(markers))
    }
    init(shop: String, items: [String], requiresTradePoints: Bool = false) {
        subject = .shop(shop, items, requiresTradePoints: requiresTradePoints)
    }
    init(reasons: Set<MaterialProgressRules.LockReason>) { subject = .evaluated(reasons) }

    @ViewBuilder
    var body: some View {
        let blocked = displayedLocks
        let reasons = LockReason.allCases.filter {
            guard blocked.contains($0) else { return false }
            if $0 == .story || $0 == .gathering, blocked.contains(.craftingBook) { return false }
            return $0 != .gathering || !blocked.contains(.story)
        }
        let groupedReasons = singleLockPerColor ? Dictionary(grouping: reasons, by: tone) : [:]
        let visibleReasons = reasons.filter { reason in
            (groupedReasons[tone(reason)]?.first ?? reason) == reason
        }
        if !visibleReasons.isEmpty {
            HStack(spacing: 3) {
                ForEach(visibleReasons, id: \.self) { reason in
                    let title = groupedReasons[tone(reason)]?.map(\.title).joined(separator: "、") ?? reason.title
                    CodexBadge(title: title, tone: tone(reason),
                               symbol: reason == .unknownSource ? "questionmark" : "lock.fill", iconOnly: true)
                        .accessibilityIdentifier("material-\(reason)-locked")
                }
            }
            .fixedSize()
        }
    }

    private var displayedLocks: Set<LockReason> {
        var reasons = progress.map(locks) ?? []
        if case .shop(_, _, requiresTradePoints: true) = subject { reasons.insert(.tradePoints) }
        return reasons
    }

    private func tone(_ reason: LockReason) -> CodexBadge.Tone {
        switch reason {
        case .map: .green
        case .tradePoints: .purple
        case .unknownSource: .blue
        default: .gold
        }
    }

    private func locks(_ progress: MaterialSaveProgress) -> Set<LockReason> {
        let rules = MaterialProgressRules.bundled
        switch subject {
        case .item(let id): return rules.locks(item: id, progress: progress)
        case .shoppingItem(let id, let drops):
            var reasons = rules.locks(item: id, progress: progress)
            if rules.isMissingDropBook(for: id, drops: drops, progress: progress) { reasons.insert(.dropBook) }
            return reasons
        case .dropBooks(let drops): return rules.isMissingDropBook(for: drops, progress: progress) ? [.dropBook] : []
        case .drop(let drop): return rules.locks(drop: drop, progress: progress)
        case .drops(let drops): return rules.locks(drops: drops, progress: progress)
        case .recipe(let id): return rules.locks(recipe: id, progress: progress)
        case .equipment(let id): return rules.locks(equipment: id, progress: progress)
        case .materials(let items, let requirements):
            return rules.locks(materials: items, requirements: requirements, progress: progress)
        case .maps(let codes): return !codes.isEmpty && codes.allSatisfy(progress.maps.isLocked) ? [.map] : []
        case .source(let item, let map, let markers):
            return rules.locks(source: item, map: map, markers: markers, progress: progress)
        case .shop(let shop, let items, _): return rules.locks(shop: shop, items: items, progress: progress)
        case .evaluated(let reasons): return reasons
        }
    }
}
