import Foundation

struct ShoppingItem: Identifiable, Codable, Hashable, Sendable {
    struct Hunt: Codable, Hashable, Sendable {
        let configurations: [String]
        let counter: Int?
        var baseline: Int? = nil
        var taskTitle: String? = nil
    }

    struct TeammateCoverage: Codable, Hashable, Sendable {
        let slot: Int
        let savedAt: Date
        var quantities: [Int: Int]
        var manualQuantity: Int?

        var total: Int { quantities.values.reduce(0, +) }

        func manualTarget(fallback quantity: Int) -> Int {
            // Legacy records only stored the larger of the manual target and the teammate total.
            manualQuantity ?? (quantity > total ? quantity : 0)
        }
    }

    let id, name: String
    var quantity: Int
    var unknown = false
    var prerequisite = false
    var done = false
    var teammateCoverage: TeammateCoverage?
    var hunt: Hunt? = nil

    var amount: String {
        if hunt != nil { return "还差 \(quantity) 只" }
        if unknown { return quantity == 0 ? "数量待填" : "至少 ×\(quantity)" }
        return "×\(quantity)"
    }

    func kills(in progress: GuildTaskSave.Progress?) -> Int? {
        guard let hunt else { return nil }
        if hunt.taskTitle != nil, progress?.claimed.contains(id) == true { return quantity }
        guard let counter = hunt.counter, let kills = progress?.kills(for: counter),
              let baseline = hunt.taskTitle == nil ? hunt.baseline : 0 else { return nil }
        return min(quantity, max(0, kills - baseline))
    }

    func isDone(in progress: GuildTaskSave.Progress?) -> Bool {
        done || kills(in: progress) == quantity
    }
}

struct TeammateMaterialNeed {
    let memberID: Int
    let item: ShoppingItem

    static func missing(for teammates: [TeammateSave.Teammate], names: [String: String]? = nil) -> [Self] {
        let names = names ?? itemNames(for: Set(teammates.flatMap(\.needs).filter { $0.missing > 0 }.map(\.id)))
        return teammates.flatMap { teammate in
            teammate.needs.filter { $0.missing > 0 }.map { need in
                Self(memberID: teammate.id,
                     item: ShoppingItem(id: need.id, name: names[need.id] ?? "未收录道具", quantity: need.missing))
            }
        }
    }

    static func itemNames(for ids: Set<String>) -> [String: String] {
        guard !ids.isEmpty, let json = try? JSONEncoder().encode(ids) else { return [:] }
        let rows = book.query("select id,name from entry where id in (select value from json_each(?))",
                              [String(decoding: json, as: UTF8.self)])
        return Dictionary(uniqueKeysWithValues: rows.map { ($0[0], $0[1]) })
    }
}

struct EquipmentPreparation: Decodable, Sendable {
    struct Result: Sendable {
        let items: [ShoppingItem]
        let equipmentToAcquire: Int
    }

    private struct Requirements: Decodable, Sendable {
        let materials: [Int: Int]
        let acquisitionTargets: [UInt32]
    }

    private struct Plan: Decodable, Sendable {
        let materials: [Int: Int]
        let acquisitionTargets: [UInt32]
        let uniqueWeapon: UInt32?
        let uniqueForms: [UInt32]?
        let fallback: Requirements?
    }

    private let units: [Int: [Int: [Plan]]]
    private let rush: Requirements
    private let accessories: [Int: Int]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "equipment-preparation", withExtension: "json",
                                       subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func missing(for snapshot: TeammateSave) -> Result? {
        guard let inventory = snapshot.progress.inventory else { return nil }
        let members = snapshot.skillSquads.flatMap { $0 }
        guard !members.isEmpty else { return nil }
        let plannedWeapons = members.filter { $0.id != 0 }.flatMap { member in
            let focuses = units[member.skills.battlePC, default: [:]]
            let focus = (1...3).contains(member.skills.equipmentFocus) ? member.skills.equipmentFocus : 1
            return focuses[focus, default: []].map { (member, $0) }
        }
        var preferredOwners: [UInt32: Int] = [:]
        for (index, entry) in plannedWeapons.enumerated() {
            if let weapon = entry.1.uniqueWeapon,
               let forms = entry.1.uniqueForms, !entry.0.skills.equippedArtItems.isDisjoint(with: forms) {
                if preferredOwners[weapon] == nil { preferredOwners[weapon] = index }
            }
        }
        var claimed: Set<UInt32> = []
        var materials = accessories
        var acquisitions: Set<UInt32> = []
        if members.contains(where: { $0.id == 0 }) {
            materials.merge(rush.materials, uniquingKeysWith: +)
            acquisitions.formUnion(rush.acquisitionTargets)
        }
        for (index, entry) in plannedWeapons.enumerated() {
            let plan = entry.1
            if let weapon = plan.uniqueWeapon, preferredOwners[weapon, default: index] != index
                || !claimed.insert(weapon).inserted {
                if let fallback = plan.fallback {
                    materials.merge(fallback.materials, uniquingKeysWith: +)
                    acquisitions.formUnion(fallback.acquisitionTargets)
                }
            } else {
                materials.merge(plan.materials, uniquingKeysWith: +)
                acquisitions.formUnion(plan.acquisitionTargets)
            }
        }
        var missing: [String: Int] = [:]
        for (item, needed) in materials {
            // The current shared material bag is the stock carried into the new run.
            let owned = item >> 16 == 0x8a ? inventory[UInt32(item), default: 0] : 0
            if needed > owned { missing["item:\(item)"] = needed - owned }
        }
        let names = TeammateMaterialNeed.itemNames(for: Set(missing.keys))
        let items = missing.map { id, quantity in
            ShoppingItem(id: id, name: names[id] ?? "未收录道具", quantity: quantity)
        }.sorted {
            if $0.quantity != $1.quantity { return $0.quantity > $1.quantity }
            if $0.name == $1.name { return $0.id < $1.id }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        return Result(items: items, equipmentToAcquire: acquisitions.count)
    }
}

@Observable final class ShoppingStore {
    private(set) var items: [ShoppingItem]
    private(set) var equipmentItems: [ShoppingItem]
    private var localGameTracking: GameMaterialTracking?
    private var lanGameTracking: GameMaterialTracking?
    private var dismissedGameItems: [String: Set<String>]
    var usesLANTracking = false
    private var trackingSource: String { usesLANTracking ? "lan" : "local" }
    var gameTracking: GameMaterialTracking? {
        guard let snapshot = usesLANTracking ? lanGameTracking : localGameTracking else { return nil }
        let dismissed = dismissedGameItems[trackingSource, default: []]
        guard !dismissed.isEmpty else { return snapshot }
        return GameMaterialTracking(schema: snapshot.schema, updatedAt: snapshot.updatedAt,
                                    items: snapshot.items.filter { !dismissed.contains($0.id) })
    }
    var isCartEmpty: Bool { items.isEmpty && equipmentItems.isEmpty && (gameTracking?.items.isEmpty ?? true) }
    private(set) var gameFolder: Data?
    private let defaults: UserDefaults
    private let key = "wiki.shopping.items.v1"
    private let equipmentKey = "wiki.shopping.equipmentPreparation.v1"
    private let gameKey = "wiki.shopping.gameTracking.v1"
    private let folderKey = "wiki.shopping.gameFolder.v1"
    private let dismissedKey = "wiki.shopping.dismissedGameItems.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([ShoppingItem].self, from: $0) } ?? []
        equipmentItems = defaults.data(forKey: equipmentKey)
            .flatMap { try? JSONDecoder().decode([ShoppingItem].self, from: $0) } ?? []
        localGameTracking = defaults.data(forKey: gameKey).flatMap { try? GameMaterialTracking.decode($0) }
        gameFolder = defaults.data(forKey: folderKey)
        dismissedGameItems = (defaults.dictionary(forKey: dismissedKey) as? [String: [String]] ?? [:]).mapValues(Set.init)
    }

    func routeItems(guildProgress: GuildTaskSave.Progress?) -> [ShoppingItem] {
        var pending = items.compactMap { stored -> ShoppingItem? in
            guard !stored.isDone(in: guildProgress) else { return nil }
            var item = stored
            item.quantity -= stored.kills(in: guildProgress) ?? 0
            return item
        }
        let externallyCalculated = equipmentItems + (gameTracking?.items.map(\.shoppingItem) ?? [])
        for item in externallyCalculated where !item.done {
            if let index = pending.firstIndex(where: { $0.id == item.id }) {
                // These are already deficits, each calculated against the same stock.
                pending[index].quantity = max(pending[index].quantity, item.quantity)
                pending[index].unknown = pending[index].unknown || item.unknown
            } else {
                pending.append(item)
            }
        }
        return pending
    }

    func updateGameTracking(_ value: GameMaterialTracking, folder: Data) {
        keepDismissedItems(in: value, source: "local")
        if localGameTracking != value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: gameKey)
            localGameTracking = value
        }
        if gameFolder != folder {
            defaults.set(folder, forKey: folderKey)
            gameFolder = folder
        }
    }

    func updateLANTracking(_ value: GameMaterialTracking?) {
        if let value { keepDismissedItems(in: value, source: "lan") }
        if lanGameTracking != value { lanGameTracking = value }
    }

    func clearCart() {
        if let gameTracking {
            let dismissed = dismissedGameItems[trackingSource, default: []].union(gameTracking.items.map(\.id))
            setDismissedItems(dismissed, source: trackingSource)
        }
        items.removeAll()
        replaceEquipmentPreparation([])
        save()
    }

    func replaceEquipmentPreparation(_ additions: [ShoppingItem]) {
        equipmentItems = additions
        saveEquipmentPreparation()
    }

    func toggleEquipmentPreparation(_ id: String) {
        guard let index = equipmentItems.firstIndex(where: { $0.id == id }) else { return }
        equipmentItems[index].done.toggle()
        saveEquipmentPreparation()
    }

    func removeEquipmentPreparation(_ id: String) {
        equipmentItems.removeAll { $0.id == id }
        saveEquipmentPreparation()
    }

    private func saveEquipmentPreparation() {
        if let data = try? JSONEncoder().encode(equipmentItems) { defaults.set(data, forKey: equipmentKey) }
    }

    func includeGameTracking() {
        setDismissedItems([], source: trackingSource)
    }

    private func keepDismissedItems(in snapshot: GameMaterialTracking, source: String) {
        guard let dismissed = dismissedGameItems[source] else { return }
        setDismissedItems(dismissed.intersection(snapshot.items.map(\.id)), source: source)
    }

    private func setDismissedItems(_ ids: Set<String>, source: String) {
        guard ids != dismissedGameItems[source, default: []] else { return }
        dismissedGameItems[source] = ids.isEmpty ? nil : ids
        defaults.set(dismissedGameItems.mapValues { $0.sorted() }, forKey: dismissedKey)
    }

    func add(_ additions: [ShoppingItem], asMinimum: Bool = false) {
        for new in additions {
            guard let i = items.firstIndex(where: { $0.id == new.id }) else {
                items.append(new)
                continue
            }
            if items[i].done {
                if asMinimum, items[i].quantity >= new.quantity, !items[i].unknown { continue }
                if !new.prerequisite {
                    var restarted = new
                    if var coverage = items[i].teammateCoverage {
                        coverage.manualQuantity = new.quantity
                        restarted.quantity = max(new.quantity, coverage.total)
                        restarted.teammateCoverage = coverage
                    }
                    items[i] = restarted
                }
            } else {
                let coverage = items[i].teammateCoverage
                let manual = coverage?.manualTarget(fallback: items[i].quantity) ?? items[i].quantity
                let target: Int
                if asMinimum || new.prerequisite || items[i].prerequisite {
                    target = max(manual, new.quantity)
                    items[i].prerequisite = items[i].prerequisite && new.prerequisite
                } else {
                    let sum = manual.addingReportingOverflow(new.quantity)
                    target = sum.overflow ? Int.max : sum.partialValue
                }
                items[i].teammateCoverage?.manualQuantity = target
                items[i].quantity = max(target, coverage?.total ?? 0)
                items[i].unknown = items[i].unknown || new.unknown
            }
        }
        save()
    }

    func toggle(_ id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].done.toggle()
        save()
    }

    @discardableResult
    func coverTeammateNeeds(_ needs: [TeammateMaterialNeed], save snapshot: TeammateSave) -> Int {
        let groups = Dictionary(grouping: needs.filter { $0.item.quantity > 0 }, by: { $0.item.id })
        let orderedGroups = groups.values.sorted {
            $0[0].item.name.localizedStandardCompare($1[0].item.name) == .orderedAscending
        }
        let deficits = snapshot.missingQuantitiesByItem
        for group in orderedGroups {
            let first = group[0]
            let id = first.item.id
            let index = items.firstIndex(where: { $0.id == id })
            let existing = index.flatMap { items[$0].done ? nil : items[$0] }
            let previous = index.flatMap { items[$0].teammateCoverage }
            var quantities = previous.map {
                Dictionary(uniqueKeysWithValues: $0.quantities.keys.map { member in (member, deficits[id]?[member] ?? 0) })
            } ?? [:]
            for need in group {
                quantities[need.memberID] = need.item.quantity
            }
            var item = existing ?? first.item
            let manual = existing.map { $0.teammateCoverage?.manualTarget(fallback: $0.quantity) ?? $0.quantity } ?? 0
            let coverage = ShoppingItem.TeammateCoverage(slot: snapshot.id, savedAt: snapshot.date,
                                                         quantities: quantities, manualQuantity: manual)
            item.quantity = max(manual, coverage.total)
            item.teammateCoverage = coverage
            if let index {
                items[index] = item
            } else {
                items.append(item)
            }
        }
        if !groups.isEmpty { save() }
        return groups.count
    }

    func refreshTeammateNeeds(from snapshot: TeammateSave) {
        guard items.contains(where: { $0.teammateCoverage != nil }) else { return }
        let deficits = snapshot.missingQuantitiesByItem
        let updated = items.map { item in
            guard let previous = item.teammateCoverage else { return item }
            let current = deficits[item.id, default: [:]]
            let quantities = Dictionary(uniqueKeysWithValues: previous.quantities.keys.map { ($0, current[$0, default: 0]) })
            let manual = previous.manualTarget(fallback: item.quantity)
            let coverage = ShoppingItem.TeammateCoverage(slot: snapshot.id, savedAt: snapshot.date,
                                                         quantities: quantities, manualQuantity: manual)
            var item = item
            item.teammateCoverage = coverage
            item.quantity = max(manual, coverage.total)
            if coverage.total == 0 && manual == 0 && !item.unknown {
                item.done = true
            } else if coverage.total > 0 && quantities != previous.quantities {
                item.done = false
            }
            return item
        }
        if updated != items {
            items = updated
            save()
        }
    }

    func setQuantity(_ quantity: Int, for id: String) {
        guard quantity > 0, let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].quantity = quantity
        items[i].unknown = false
        items[i].teammateCoverage = nil
        save()
    }

    func remove(_ id: String) {
        items.removeAll { $0.id == id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key) }
    }
}

struct FarmSource: Hashable, Sendable {
    let item, map, region, place, method, target, name, marker, point, note: String
    let x, y: Double?
    let rank: Int
    var drop: MaterialProgressRules.Drop? = nil
    var accessMap: String? = nil
    var onceOnly = false
    var spawnResource: String? = nil
    var action: String {
        let activity = target.isEmpty ? name.components(separatedBy: " · ").first ?? name : method
        return [activity, target, marker.isEmpty ? point : marker].joined(separator: "|")
    }
}

struct ShoppingAlternative: Hashable, Sendable {
    let item, target, title, note: String
    var quest = false
    var shopItems: [String]? = nil
    var drops: Set<MaterialProgressRules.Drop> = []
    var mapLocked = false
}

struct ShoppingActivity: Identifiable, Sendable {
    struct Detail: Identifiable, Sendable {
        let id: [String]
        let item, tier, note: String
        let target, focusMarker: String
        let markers: Set<String>
        let drops: Set<MaterialProgressRules.Drop>
        let monsterConfigurations: Set<Int>
        let onceOnly: Bool
    }

    let id: [String]
    var details: [Detail]
    var title: String { id.filter { !$0.isEmpty }.joined(separator: " · ") }

    static func key(_ row: FarmSource) -> [String] {
        if row.target.isEmpty { return [row.name.components(separatedBy: " · ").first ?? row.name] }
        if row.method == "宝箱" { return [row.name] }
        return [row.method, row.name]
    }

    init(id: [String], rows: [FarmSource]) {
        self.id = id
        let groups = Dictionary(grouping: rows) { row in
            let tier = row.target.isEmpty ? row.name.components(separatedBy: " · ").dropFirst().joined(separator: " · ") : ""
            return [row.item, tier, row.note]
        }
        details = groups.keys.sorted { $0.lexicographicallyPrecedes($1) }.map { key in
            let sources = groups[key, default: []]
            let mappedSources = sources.filter { !$0.marker.isEmpty && $0.x != nil && $0.y != nil }
            let destination = mappedSources.first ?? sources.first
            let configurations = Set(sources.compactMap { row -> Int? in
                guard row.target.hasPrefix("monster:") else { return nil }
                return Int(row.target.dropFirst("monster:".count))
            })
            return Detail(id: key, item: key[0], tier: key[1], note: key[2],
                          target: destination?.target ?? "", focusMarker: mappedSources.first?.marker ?? "",
                          markers: Set(mappedSources.map(\.marker)), drops: Set(sources.compactMap(\.drop)),
                          monsterConfigurations: configurations, onceOnly: sources.contains(where: \.onceOnly))
        }
    }
}

struct ShoppingStop: Identifiable, Sendable {
    let id, region, place: String
    let activities: [ShoppingActivity]
    let markers: Set<String>
    var displayPlace: String { region == place || region.isEmpty ? place : region + " · " + place }
    func contains(item: String) -> Bool {
        activities.contains { $0.details.contains { $0.item == item } }
    }

    func materialMarkers(_ item: String) -> Set<String> {
        Set(activities.flatMap(\.details).filter { $0.item == item }.flatMap(\.markers))
    }

    func monsterDrops(for item: String) -> Set<MaterialProgressRules.Drop> {
        let sources = activities.flatMap(\.details).filter { $0.item == item }
        guard !sources.contains(where: { $0.drops.isEmpty }) else { return [] }
        return Set(sources.flatMap(\.drops))
    }
    var monsterConfigurationsByMarker: [String: Set<Int>] {
        activities.flatMap(\.details).reduce(into: [:]) { configurations, detail in
            guard !detail.monsterConfigurations.isEmpty else { return }
            for marker in detail.markers {
                configurations[marker, default: []].formUnion(detail.monsterConfigurations)
            }
        }
    }

    let recommendedItemCount: Int
}

struct ShoppingPlan: Sendable {
    var purchases: [ShoppingPurchaseStop] = []
    var stops: [ShoppingStop] = []
    var alternatives: [ShoppingAlternative] = []
    var exhausted: [ShoppingItem] = []
    var eventBattles: [ShoppingItem] = []
    var missing: [ShoppingItem] = []
    var sourceChoices: [String: [[FarmSource]]] = [:]
    var sourceIndex: [String: Int] = [:]

    mutating func cycleSource(for item: String) -> String? {
        guard let choices = sourceChoices[item], choices.count > 1 else { return nil }
        let index = (sourceIndex[item, default: 0] + 1) % choices.count
        let rows = choices[index]
        guard let row = rows.first else { return nil }
        sourceIndex[item] = index
        for i in stops.indices.reversed() {
            let stop = stops[i]
            guard stop.contains(item: item) || stop.id == row.map else { continue }
            var activities = stop.activities.compactMap { activity -> ShoppingActivity? in
                var remaining = activity
                remaining.details.removeAll { $0.item == item }
                return remaining.details.isEmpty ? nil : remaining
            }
            if stop.id == row.map { Self.add(rows, to: &activities) }
            if activities.isEmpty {
                stops.remove(at: i)
            } else {
                stops[i] = Self.stop(id: stop.id, region: stop.region, place: stop.place, activities: activities)
            }
        }
        if !stops.contains(where: { $0.id == row.map }) {
            var activities: [ShoppingActivity] = []
            Self.add(rows, to: &activities)
            stops.append(Self.stop(id: row.map, region: row.region, place: row.place, activities: activities))
        }
        proven = false
        return row.map
    }

    private static func add(_ rows: [FarmSource], to activities: inout [ShoppingActivity]) {
        guard let row = rows.first else { return }
        let activity = ShoppingActivity(id: ShoppingActivity.key(row), rows: rows)
        if let index = activities.firstIndex(where: { $0.id == activity.id }) {
            activities[index].details.append(contentsOf: activity.details)
        } else {
            activities.append(activity)
        }
    }

    private static func stop(id: String, region: String, place: String, activities: [ShoppingActivity]) -> ShoppingStop {
        let details = activities.flatMap(\.details)
        return ShoppingStop(id: id, region: region, place: place, activities: activities,
                            markers: Set(details.flatMap(\.markers)), recommendedItemCount: Set(details.map(\.item)).count)
    }

    var proven = false
}

enum DismantleSourceFilter: String, Sendable {
    case all, shops, monsters

    static let storageKey = "wiki.material.dismantleSourceFilter"
    static let repeatableOnlyKey = "wiki.material.dismantleRepeatableDropsOnly"
    static let initial: Self = UserDefaults.standard.bool(forKey: "wiki.material.dismantleShopsOnly") ? .shops : .all
}

struct ShoppingPurchaseOptions: Equatable, Sendable {
    var dismantleSource = DismantleSourceFilter.all
    var includesTradeLocked = false
    var repeatableDismantleDropsOnly = false

    var includesDismantling: Bool { dismantleSource != .monsters && (dismantleSource == .shops || includesTradeLocked) }
}

struct ShoppingPurchaseStop: Identifiable, Sendable {
    struct Line: Identifiable, Sendable {
        let productID, productName: String
        let quantity: Int
        let cost: Decimal?
        let requiresTradePoints: Bool
        let tradeCondition: String
        let dismantles: Bool
        let targets: [ShoppingItem]

        var id: [String] { [productID, requiresTradePoints ? "trade" : "ordinary", dismantles ? "dismantle" : "direct"] }
    }

    let id, title, district: String
    let lines: [Line]

    var items: [ShoppingItem] { lines.flatMap(\.targets) }

    func contains(item: String) -> Bool { items.contains { $0.id == item } }
}

private struct ShoppingPurchaseOffer: Hashable {
    let shop, shopName, city, map, product, productName: String
    let unitPrice, dismantleFee: Int?
    let trade: Bool
    let tradeCondition: String
    let dismantles: Bool

    var unitCost: Int? {
        guard let unitPrice else { return nil }
        if !dismantles { return unitPrice }
        return dismantleFee.map { unitPrice + $0 }
    }

    var cityKey: String { city.isEmpty ? shop : city }

    func cost(quantity: Int) -> Decimal? { unitCost.map { Decimal($0) * Decimal(quantity) } }
}

private struct ShoppingPurchaseChoice {
    let target: ShoppingItem
    let offer: ShoppingPurchaseOffer
    let yield: Int

    var quantity: Int { max(1, target.quantity / yield + (target.quantity % yield == 0 ? 0 : 1)) }

    func order(afterBuying alreadyPlanned: Int) -> (Int, Decimal, Int, Int, String, String) {
        let extra = max(0, quantity - alreadyPlanned)
        let cost = extra == 0 ? 0 : offer.cost(quantity: extra)
        return (cost == nil ? 1 : 0, cost ?? 0, offer.trade ? 1 : 0, offer.dismantles ? 1 : 0, offer.shop, offer.product)
    }
}

struct ShoppingSources: Sendable {
    let rows: [FarmSource]
    let alternatives: [ShoppingAlternative]
    let items: [ShoppingItem]
    let purchases: [ShoppingPurchaseStop]
    let exhausted: Set<String>
    let skippedEvents: Set<String>
    let currentMap: String?

    private static let rareDefeatFlags: [String: Int] = {
        guard let url = Bundle.main.url(forResource: "rare-defeat-flags", withExtension: "json",
                                        subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
    }()

    init(items: [ShoppingItem], database: Library, progress: MaterialSaveProgress? = nil,
         guildProgress: GuildTaskSave.Progress? = nil, purchaseOptions: ShoppingPurchaseOptions = .init()) {
        self.items = items
        let hunts = items.filter { $0.hunt != nil }
        let materials = items.filter { $0.hunt == nil }
        currentMap = hunts.isEmpty ? nil : progress?.maps.currentMap.map(WikiMapIndex.shared.canonical)
        let ids = String(decoding: (try? JSONEncoder().encode(materials.map(\.id))) ?? Data(), as: UTF8.self)
        let wanted = "select value from json_each(?1)"
        let (farm, unlocated, blocked, farmEvents) = Self.farming(ids: ids, database: database,
            defeatedRareFlags: progress?.flags.defeatedRareFlags ?? [], includesEventBattles: false,
            includesEquipmentDrops: purchaseOptions.dismantleSource == .monsters,
            repeatableEquipmentDropsOnly: purchaseOptions.repeatableDismantleDropsOnly)
        let (hunting, huntingAlternatives, defeated, huntEvents) = Self.hunting(hunts, database: database,
            progress: progress, guildProgress: guildProgress, includesEventBattles: false)
        exhausted = blocked.union(defeated)
        skippedEvents = farmEvents.union(huntEvents)
        var other = unlocated.union(huntingAlternatives)
        purchases = progress.map {
            Self.purchaseStops(items: materials, ids: ids, database: database, progress: $0, options: purchaseOptions)
        } ?? []
        for r in database.query("""
            select g.b,e.id,e.name,g.label,coalesce(d.note,''),
                coalesce((select j.value->>1 from json_each(e.fields) j where j.value->>0='城市' limit 1),'')
            from edge g join entry e on e.id=g.a left join relation_detail d using(a,b,label)
            where g.b in (\(wanted)) and g.label in ('普通商品','交易解锁商品','宝箱奖励','领取奖励','装备拆解','获得物品')
            """, [ids]) {
            if r[3] == "装备拆解", purchaseOptions.dismantleSource == .monsters { continue }
            let shopItems: [String]? = switch r[3] {
            case "普通商品": [r[0]]
            case "交易解锁商品": []
            default: nil
            }
            let title = combined(r[5], r[2])
            other.insert(.init(item: r[0], target: r[1], title: title,
                               note: [r[3],r[4]].filter { !$0.isEmpty }.joined(separator: " · "), shopItems: shopItems))
        }
        for item in materials {
            guard let quests = WalkthroughContent.rewardQuestsByItem[item.name],
                  database.query("select id from entry where kind='物品' and name=? limit 2", [item.name]) == [[item.id]] else { continue }
            for q in quests {
                let conditions = q.itemRewards.contains { $0.name == item.name } ? [] :
                    q.additionalRewards.filter { $0.items.contains { $0.name == item.name } }.map(\.condition)
                other.insert(.init(item: item.id, target: q.id, title: q.title,
                                   note: (["支线任务奖励", q.acceptance.city ?? ""] + conditions).filter { !$0.isEmpty }.joined(separator: " · "), quest: true))
            }
        }
        let purchasable = Set(purchases.flatMap { $0.items.map(\.id) })
        rows = farm.filter { !purchasable.contains($0.item) } + hunting
        alternatives = other.filter { !purchasable.contains($0.item) }
            .sorted { ($0.item,$0.title,$0.target,$0.note) < ($1.item,$1.title,$1.target,$1.note) }
    }

    private static func purchaseStops(items: [ShoppingItem], ids: String, database: Library,
                                      progress: MaterialSaveProgress, options: ShoppingPurchaseOptions) -> [ShoppingPurchaseStop] {
        let wanted = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { $0.quantity >= $1.quantity ? $0 : $1 })
        let rules = MaterialProgressRules.bundled
        let candidates = database.query("""
            with products(material, product, yield, dismantle) as (
                select value,value,1,0 from json_each(?1)
                union all
                select g.b,g.a,cast(d.amount as integer),1 from edge g
                join relation_detail d using(a,b,label)
                where ?2='1' and g.label='装备拆解' and cast(d.amount as integer)>0
                    and g.b in (select value from json_each(?1))
            )
            select p.material,p.product,p.yield,p.dismantle,s.id,s.name,
                coalesce((select f.value->>1 from json_each(s.fields) f where f.value->>0='城市' limit 1),''),
                product.name,g.label,coalesce(d.note,''),
                coalesce((select f.value->>1 from json_each(product.fields) f where f.value->>0='基础买价' limit 1),''),
                coalesce((select f.value->>1 from json_each(product.fields) f where f.value->>0='拆解费用' limit 1),'')
            from products p join entry product on product.id=p.product
            join edge g on g.b=p.product and (g.label='普通商品' or (?3='1' and g.label='交易解锁商品'))
            join entry s on s.id=g.a and s.kind='商店' left join relation_detail d using(a,b,label)
            """, [ids, options.includesDismantling ? "1" : "0", options.includesTradeLocked ? "1" : "0"])
        let choices = candidates.compactMap { row -> ShoppingPurchaseChoice? in
            let trade = row[8] == "交易解锁商品"
            guard let item = wanted[row[0]], let yield = Int(row[2]), yield > 0,
                  let map = rules.confirmedPurchaseMap(item: row[1], shop: row[4], requiresTradePoints: trade,
                                                       progress: progress) else { return nil }
            let terms = ShopDirectory.tradeTerms(row[9])
            let city = WikiMapIndex.shared.submaps.first(where: { $0.code == map })?.region ?? ""
            let offer = ShoppingPurchaseOffer(shop: row[4], shopName: row[5], city: city.isEmpty ? row[6] : city,
                                              map: map, product: row[1], productName: row[7],
                                              unitPrice: trade ? terms.price : Int(row[10]), dismantleFee: Int(row[11]),
                                              trade: trade, tradeCondition: terms.requirements,
                                              dismantles: row[3] == "1")
            return ShoppingPurchaseChoice(target: item, offer: offer, yield: yield)
        }
        let cities = Dictionary(grouping: choices, by: { $0.offer.cityKey })
        var remaining = Set(choices.map { $0.target.id })
        var stops: [ShoppingPurchaseStop] = []
        while !remaining.isEmpty {
            let cityPlans = cities.mapValues { choices in
                purchaseChoices(choices.filter { remaining.contains($0.target.id) })
            }
            guard let best = cityPlans.min(by: { left, right in
                func score(_ choices: [ShoppingPurchaseChoice]) -> (Int, Int, Decimal) {
                    let groups = Dictionary(grouping: choices, by: \.offer)
                    let prices = groups.compactMap { offer, rows in
                        offer.cost(quantity: rows.map(\.quantity).max() ?? 0)
                    }
                    return (-choices.count, groups.count - prices.count, prices.reduce(0, +))
                }
                let lhs = score(left.value), rhs = score(right.value)
                return lhs == rhs ? left.key < right.key : lhs < rhs
            }), !best.value.isEmpty else { break }
            let shops = Dictionary(grouping: best.value, by: { $0.offer.shop })
            for shop in shops.keys.sorted() {
                guard let rows = shops[shop], let offer = rows.first?.offer else { continue }
                let lines = Dictionary(grouping: rows, by: \.offer).map { product, choices in
                    let quantity = choices.map(\.quantity).max() ?? 1
                    return ShoppingPurchaseStop.Line(productID: product.product, productName: product.productName,
                        quantity: quantity, cost: product.cost(quantity: quantity), requiresTradePoints: product.trade,
                        tradeCondition: product.tradeCondition, dismantles: product.dismantles,
                        targets: choices.map(\.target).sorted { $0.name < $1.name })
                }.sorted { ($0.dismantles ? 1 : 0, $0.productName, $0.productID) < ($1.dismantles ? 1 : 0, $1.productName, $1.productID) }
                stops.append(.init(id: shop, title: combined(offer.city, offer.shopName),
                                   district: database.get("map:" + offer.map)?.name ?? "", lines: lines))
            }
            remaining.subtract(best.value.map { $0.target.id })
        }
        return stops
    }

    private static func purchaseChoices(_ candidates: [ShoppingPurchaseChoice]) -> [ShoppingPurchaseChoice] {
        let options = Dictionary(grouping: candidates, by: { $0.target.id }).values.sorted {
            ($0.count, $0.first?.target.id ?? "") < ($1.count, $1.first?.target.id ?? "")
        }
        var quantities: [ShoppingPurchaseOffer: Int] = [:]
        return options.compactMap { choices in
            guard let best = choices.min(by: { $0.order(afterBuying: quantities[$0.offer, default: 0])
                < $1.order(afterBuying: quantities[$1.offer, default: 0]) }) else { return nil }
            quantities[best.offer] = max(quantities[best.offer, default: 0], best.quantity)
            return best
        }
    }

    fileprivate static func farming(ids: String, database: Library, mapIDs: String? = nil, defeatedRareFlags: Set<Int>,
                                    includesEventBattles: Bool = true, includesEquipmentDrops: Bool = false,
                                    repeatableEquipmentDropsOnly: Bool = false)
        -> ([FarmSource], Set<ShoppingAlternative>, Set<String>, Set<String>) {
        let wanted = "select value from json_each(?1)"
        let maps = "select value from json_each(?2)"
        let gatheringFilter = mapIDs == nil ? "" : "and s.map in (\(maps))"
        let mapFilter = mapIDs == nil ? "" : "where s.map in (\(maps))"
        let equipmentDrops = includesEquipmentDrops ? """
            union all
            select g.b,s.target,'掉落装备后拆解',s.note,s.chance,d.amount,e.name,s.item,s.method
            from edge g join item_source s on s.item=g.a join entry e on e.id=g.a
            left join relation_detail d using(a,b,label)
            where g.b in (\(wanted)) and g.label='装备拆解' and s.target glob 'monster:*'
            """ : ""
        let raw = database.query("""
            with loot(item,config,method,note,chance,yield,captured,dropItem,dropMethod) as (
                select s.item,s.target,'讨伐',s.note,s.chance,s.amount,'',s.item,s.method from item_source s
                where s.item in (\(wanted)) and s.target glob 'monster:*'
                union all
                select g.b,s.target,'捕获并分解',s.note,s.chance,d.amount,c.name,s.item,s.method
                from edge g join item_source s on s.item=g.a join entry c on c.id=g.a
                left join relation_detail d on d.a=g.a and d.b=g.b and d.label=g.label
                where g.b in (\(wanted)) and g.label='捕获物分解' and s.target glob 'monster:*'
                \(equipmentDrops)
            ), sources(item,map,method,target,name,marker,point,note,chance,once_only,origin,rules,br,place,yield,captured,resource,dropItem,dropMethod) as (
                select s.item,s.map,'采集','',s.method,m.marker,m.point,s.note,s.chance,0,'','','',e.name,s.amount,'','','',''
                from item_source s join entry e on e.id=s.target
                left join marker m on m.map=s.map and m.marker=s.marker and m.type='dig'
                where s.item in (\(wanted)) and s.map<>'' \(gatheringFilter)
                union all
                select l.item,p.map,l.method,l.config,e.name,m.marker,p.point,l.note,l.chance,p.once_only,p.origin,p.rules,p.br,p.place,l.yield,l.captured,p.resource,l.dropItem,l.dropMethod
                from loot l join entry e on e.id=l.config left join spawn p on p.config=l.config
                left join marker m on m.map=p.map and m.resource=p.resource and m.point=p.point and m.type='enemy'
            )
            select distinct s.item,s.map,ms.area,coalesce(me.name,s.place),s.method,s.target,s.name,
                s.marker,s.point,m.u*ms.width,m.v*ms.height,s.note,s.chance,s.once_only,s.origin,s.rules,s.br,s.yield,s.captured,s.resource,s.dropItem,s.dropMethod
            from sources s left join map_sheet ms on ms.code=s.map left join entry me on me.id='map:'||s.map
            left join marker m on m.map=s.map and m.marker=s.marker
            \(mapFilter)
            order by 1,2,5,6,8,12,13,16
            """, mapIDs.map { [ids, $0] } ?? [ids])
        struct MonsterSource: Hashable {
            let item, name, method, equipment: String
        }
        var located = Set<MonsterSource>()
        var events = Set<MonsterSource>()
        var unlocated: [MonsterSource: Set<MaterialProgressRules.Drop>] = [:]
        var other = Set<ShoppingAlternative>()
        var exhausted = Set<String>()
        var farm: [FarmSource] = []
        for r in raw {
            let gather = r[4] == "采集"
            let equipment = r[4] == "掉落装备后拆解"
            if equipment && repeatableEquipmentDropsOnly,
               r[1].isEmpty || r[14] != "野外刷新" || r[13] != "0" { continue }
            let once = r[13] == "1" && r[14] == "野外刷新"
            let drop = gather ? nil : MaterialProgressRules.Drop(item: r[20], monster: r[5], method: r[21])
            if let drop {
                let source = MonsterSource(item: r[0], name: r[6], method: r[4], equipment: equipment ? r[18] : "")
                if !includesEventBattles, isEventBattle(r[14]) {
                    events.insert(source)
                    continue
                }
                if r[1].isEmpty {
                    unlocated[source, default: []].insert(drop)
                    continue
                }
                located.insert(source)
                if once, !defeatedRareFlags.isEmpty {
                    if isDefeated(map: r[1], resource: r[19], point: r[8], config: r[5], flags: defeatedRareFlags) {
                        exhausted.insert(r[0])
                        continue
                    }
                }
            }
            let chance = (r[12].components(separatedBy: "（").first ?? "")
                .replacingOccurrences(of: "满足条件时 ", with: "", options: .anchored)
            let capture = r[4] == "捕获并分解"
            let rate = chance.isEmpty ? "" : (capture ? "捕获物掉率 " + chance : (equipment ? "装备掉率 " + chance : chance))
            let lower = chance.split(whereSeparator: { !$0.isNumber }).first.flatMap { Int($0) }
            let limited = r[13] == "1" || (!r[14].isEmpty && r[14] != "野外刷新")
            let yieldLabel = gather ? "采集数量" : (capture || equipment ? "分解数量" : "掉落数量")
            let yieldText = r[17].isEmpty ? "" : yieldLabel + " ×" + r[17]
            let condition = [r[13] == "1" ? "一次性" : "", r[14] == "野外刷新" ? "" : r[14],
                             r[15], r[16].isEmpty ? "" : "BR " + r[16], gather ? "" : r[11], r[18], gather ? "" : rate, yieldText].filter { !$0.isEmpty }.joined(separator: " · ")
            let conditional = !r[15].isEmpty || !r[16].isEmpty || (!gather && !r[11].isEmpty)
            let gatherPenalty = r[6].contains("稀有") ? 80 : (r[6].contains("藏宝档") ? 110 : 0)
            let rank = (limited ? 10000 : 0) + (conditional ? 150 : 0)
                + (gather ? gatherPenalty : 100 - (lower ?? 0)) + (capture || equipment ? 20 : 0)
            farm.append(.init(item: r[0], map: WikiMapIndex.shared.canonical(r[1]), region: r[2], place: r[3],
                              method: r[4], target: r[5], name: r[6], marker: r[7], point: r[8],
                              note: condition, x: Double(r[9]), y: Double(r[10]), rank: rank, drop: drop, accessMap: r[1], onceOnly: once, spawnResource: gather ? nil : r[19]))
        }
        // A second configuration without a placement is not another way to obtain this item.
        for (source, drops) in unlocated where !located.contains(source) && !events.contains(source) {
            guard let target = drops.map(\.monster).min() else { continue }
            other.insert(.init(item: source.item, target: target, title: source.name,
                               note: combined(source.method, source.equipment, "刷新地点未定位"), drops: drops))
        }
        return (farm, other, exhausted, Set(events.map(\.item)))
    }

    private static func isEventBattle(_ origin: String) -> Bool {
        origin.hasPrefix("剧情战斗") || origin.hasPrefix("任务战斗")
    }

    private static func isDefeated(map: String, resource: String, point: String, config: String, flags: Set<Int>) -> Bool {
        let placement = [map.uppercased(), resource.uppercased(), point, config].joined(separator: "/")
        return rareDefeatFlags[placement].map(flags.contains) ?? false
    }

    fileprivate static func hunting(_ items: [ShoppingItem], database: Library, mapIDs: String? = nil,
                                    progress: MaterialSaveProgress?, guildProgress: GuildTaskSave.Progress?,
                                    includesEventBattles: Bool = true)
        -> ([FarmSource], Set<ShoppingAlternative>, Set<String>, Set<String>) {
        guard !items.isEmpty else { return ([], [], [], []) }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let matches = items.reduce(into: [String: [String]]()) { matches, item in
            matches[item.id] = item.hunt?.configurations
        }
        guard let encoded = try? JSONEncoder().encode(matches) else { return ([], [], [], []) }
        let mapFilter = mapIDs == nil ? "" : "where p.map in (select value from json_each(?2))"
        let rows = database.query("""
            select distinct h.key,m.id,m.name,p.map,coalesce(ms.area,''),coalesce(e.name,p.place,''),
                p.resource,p.point,k.marker,k.u*ms.width,k.v*ms.height,p.origin,p.once_only,p.rules,p.br
            from json_each(?1) h join json_each(h.value) c join entry m on m.id=c.value
            left join spawn p on p.config=m.id
            left join map_sheet ms on ms.code=p.map left join entry e on e.id='map:'||p.map
            left join marker k on k.map=p.map and k.resource=p.resource and k.point=p.point and k.type='enemy'
            \(mapFilter)
            order by 1,2,4,8
            """, [String(decoding: encoded, as: UTF8.self)] + (mapIDs.map { [$0] } ?? []))
        let index = WikiMapIndex.shared
        let flags = progress?.flags.defeatedRareFlags ?? []
        var sources: [FarmSource] = []
        var alternatives = Set<ShoppingAlternative>()
        var missingLocations: [String: String] = [:]
        var exhausted = Set<String>()
        var events = Set<String>()
        for row in rows {
            let (id, config, name, map, region, place) = (row[0], row[1], row[2], row[3], row[4], row[5])
            let (origin, once, rules, br) = (row[11], row[12] == "1", row[13], row[14])
            if !includesEventBattles, isEventBattle(origin) {
                events.insert(id)
                continue
            }
            if guildProgress?.locked.contains(id) == true {
                alternatives.insert(.init(item: id, target: id, title: byID[id]?.hunt?.taskTitle ?? name,
                                          note: "公会任务尚未解锁"))
                continue
            }
            if map.isEmpty { missingLocations[id] = config; continue }
            let wild = origin == "野外刷新"
            if wild && once && isDefeated(map: map, resource: row[6], point: row[7], config: config, flags: flags) {
                exhausted.insert(id)
                continue
            }
            let destination = combined(region == place ? "" : region, place)
            let condition = combined(once ? "一次性刷新" : "", rules, br.isEmpty ? "" : "BR " + br)
            if !wild || progress?.maps.isLocked(map) == true {
                alternatives.insert(.init(item: id, target: config, title: combined(name, destination),
                                          note: combined(progress?.maps.isLocked(map) == true ? "地图未解锁" : "",
                                                         wild ? "" : origin, condition)))
                continue
            }
            let rank = (once ? 500 : 0) + (rules.isEmpty ? 0 : 100) + (br.isEmpty ? 0 : 50)
            sources.append(.init(item: id, map: index.canonical(map), region: region, place: place,
                                 method: "讨伐", target: config, name: name, marker: row[8], point: row[7],
                                 note: condition, x: Double(row[9]), y: Double(row[10]), rank: rank, accessMap: map, spawnResource: row[6]))
        }
        let known = Set(sources.map(\.item)).union(alternatives.map(\.item)).union(exhausted).union(events)
        for (id, config) in missingLocations where !known.contains(id) {
            alternatives.insert(.init(item: id, target: config, title: byID[id]?.name ?? "", note: "刷新地点未定位"))
        }
        if mapIDs == nil {
            let repeatable = Set(sources.filter { $0.rank < 500 }.map(\.item))
            sources.removeAll { $0.rank >= 500 && (byID[$0.item]?.quantity ?? 0) > 1 && repeatable.contains($0.item) }
        }
        return (sources, alternatives, exhausted, events)
    }
}

struct ShoppingCurrentRegion: Sendable {
    struct Submap: Identifiable, Sendable {
        let stop: ShoppingStop
        let title: String
        let itemIDs: Set<String>
        let hasImage: Bool
        var id: String { stop.id }
    }

    let currentMap: String
    let itemIDs: Set<String>
    let progressID: UUID?
    let submaps: [Submap]

    init(currentMap: String, items: [ShoppingItem], database: Library, progress: MaterialSaveProgress?,
         guildProgress: GuildTaskSave.Progress?) {
        let index = WikiMapIndex.shared
        let currentMap = index.canonical(currentMap)
        self.currentMap = currentMap
        self.itemIDs = Set(items.map(\.id))
        progressID = progress?.snapshotID
        let defeatedRareFlags = progress?.flags.defeatedRareFlags ?? []
        let region = index.submaps.first(where: { $0.code == currentMap })?.region ?? ""
        let maps = index.submaps.filter { $0.code == currentMap || (!region.isEmpty && $0.region == region) }
        let rawCodes = maps.flatMap { index.codes(for: $0.code) }
        let mapIDs = String(decoding: (try? JSONEncoder().encode(rawCodes)) ?? Data(), as: UTF8.self)
        let ids = String(decoding: (try? JSONEncoder().encode(items.filter { $0.hunt == nil }.map(\.id))) ?? Data(), as: UTF8.self)
        let (farm, _, _, _) = ShoppingSources.farming(ids: ids, database: database, mapIDs: mapIDs,
                                                   defeatedRareFlags: defeatedRareFlags)
        let (hunts, _, _, _) = ShoppingSources.hunting(items.filter { $0.hunt != nil }, database: database, mapIDs: mapIDs,
                                                    progress: progress, guildProgress: guildProgress)
        let chests = database.query("""
            select distinct g.b,substr(p.b,5),c.id,c.name,m.marker,m.u,m.v,d.amount,d.note
            from edge p join entry c on c.id=p.a
            join edge g on g.a=c.id and g.label='宝箱奖励'
            left join marker m on m.map=substr(p.b,5) and m.marker=c.id and m.type='chest'
            left join relation_detail d on d.a=g.a and d.b=g.b and d.label=g.label
            where p.label='宝箱位置' and substr(p.b,5) in (select value from json_each(?1))
                and g.b in (select value from json_each(?2))
            order by 2,3,1
            """, [mapIDs, ids]).map { r in
            FarmSource(item: r[0], map: index.canonical(r[1]), region: "", place: "", method: "宝箱",
                       target: r[2], name: r[3], marker: r[4], point: "",
                       note: combined(r[7].isEmpty ? "" : "数量 ×" + r[7], r[8]),
                       x: Double(r[5]), y: Double(r[6]), rank: 0)
        }
        let grouped = Dictionary(grouping: farm + chests + hunts, by: \.map)
        let counts = Dictionary(grouping: maps, by: \.name).mapValues(\.count)
        var ordinals: [String: Int] = [:]
        let submaps = maps.map { map in
            let rows = grouped[map.code, default: []]
            let itemIDs = Set(rows.map(\.item))
            let groups = Dictionary(grouping: rows, by: ShoppingActivity.key)
            let activities = groups.keys.sorted { $0.lexicographicallyPrecedes($1) }.map {
                ShoppingActivity(id: $0, rows: groups[$0, default: []])
            }
            let markers = Set(activities.flatMap(\.details).flatMap(\.markers))
            let stop = ShoppingStop(id: map.code, region: map.region, place: map.name, activities: activities,
                                    markers: markers, recommendedItemCount: itemIDs.count)
            let name = map.name
            ordinals[name, default: 0] += 1
            let title = counts[name, default: 0] > 1 ? "\(name)（图 \(ordinals[name, default: 1])）" : name
            return Submap(stop: stop, title: title, itemIDs: itemIDs, hasImage: map.hasSheet)
        }
        self.submaps = submaps.filter { $0.id == currentMap } + submaps.filter { $0.id != currentMap }
    }
}

enum ShoppingLevelPreference: String, Sendable {
    case none, high, low
}

struct ShoppingOptimizer: Sendable {
    let sources: ShoppingSources
    private let reachableRows: [FarmSource]
    private let lockedRows: [FarmSource]
    private let routeRows: [FarmSource]
    private let levelPreference: ShoppingLevelPreference
    private let encounterCounts: [FarmSource: Int]
    let cover: [String: Set<String>]
    let mapsByItem: [String: Set<String>]
    let regions: [String: String]
    let quality: [String: [String: Int]]
    let currentRegion: String?
    private let progress: MaterialSaveProgress?

    init(_ sources: ShoppingSources, levelPreference: ShoppingLevelPreference = .none,
         prefersMonsterCount: Bool = false, progress: MaterialSaveProgress? = nil) {
        self.sources = sources
        self.progress = progress
        self.levelPreference = levelPreference
        let locked = sources.rows.filter { row in
            guard let progress else { return false }
            let codes = row.accessMap.map { [$0] } ?? WikiMapIndex.shared.codes(for: row.map)
            return codes.allSatisfy(progress.maps.isLocked)
        }
        lockedRows = locked
        let unavailable = Set(locked)
        let reachable = sources.rows.filter { !unavailable.contains($0) }
        reachableRows = reachable
        let leveled = Self.preferredLevelRows(reachable, preference: levelPreference, progress: progress)
        var counts: [FarmSource: Int] = [:]
        if prefersMonsterCount, let encounterSizes = EncounterSizes.bundled {
            let rank = progress?.guildTasks?.battleRank
            for row in reachable {
                guard let resource = row.spawnResource, row.target.hasPrefix("monster:"),
                      let config = Int(row.target.dropFirst("monster:".count)) else { continue }
                counts[row] = encounterSizes.minimumCount(resource: resource, point: row.point, battleRank: rank, configuration: config)
            }
        }
        encounterCounts = counts
        var highestCount: [String: Int] = [:]
        for row in leveled {
            if let count = counts[row], Self.sourceAvailable(row, progress: progress) {
                highestCount[row.item] = max(highestCount[row.item, default: 0], count)
            }
        }
        routeRows = leveled.filter { row in
            guard row.target.hasPrefix("monster:"), let maximum = highestCount[row.item] else { return true }
            return counts[row] == maximum && Self.sourceAvailable(row, progress: progress)
        }
        var cover: [String: Set<String>] = [:], options: [String: Set<String>] = [:]
        var regions: [String: String] = [:], quality: [String: [String: Int]] = [:]
        for row in routeRows {
            cover[row.map, default: []].insert(row.item)
            options[row.item, default: []].insert(row.map)
            regions[row.map] = row.region
            quality[row.map, default: [:]][row.item] = min(quality[row.map]?[row.item] ?? Int.max, row.rank)
        }
        self.cover = cover
        mapsByItem = options
        self.regions = regions
        self.quality = quality
        currentRegion = sources.currentMap.flatMap { current in
            WikiMapIndex.shared.submaps.first { $0.code == current }?.region
        }
    }

    private static func preferredLevelRows(_ rows: [FarmSource], preference: ShoppingLevelPreference,
                                           progress: MaterialSaveProgress?) -> [FarmSource] {
        guard preference != .none else { return rows }
        let availableMonsters = rows.filter {
            $0.target.hasPrefix("monster:") && sourceAvailable($0, progress: progress)
        }
        let strengths = Dictionary(uniqueKeysWithValues: Set(availableMonsters.map(\.target)).map {
            ($0, Catalog.monsterConfigurationStrength($0))
        })
        let availableByItem = Dictionary(grouping: availableMonsters, by: \.item)
        let preferred = availableByItem.mapValues { candidates in
            let knownLevels = candidates.compactMap { strengths[$0.target]?.level }
            if let level = preference == .high ? knownLevels.max() : knownLevels.min() {
                return Set(candidates.filter { strengths[$0.target]?.level == level })
            }
            if preference == .low, let hp = candidates.compactMap({ strengths[$0.target]?.hp }).min() {
                return Set(candidates.filter { strengths[$0.target]?.hp == hp })
            }
            return Set(candidates)
        }
        return rows.filter { row in
            guard row.target.hasPrefix("monster:"), let choices = preferred[row.item] else { return true }
            return choices.contains(row)
        }
    }

    private static func sourceAvailable(_ row: FarmSource, progress: MaterialSaveProgress?) -> Bool {
        guard let progress else { return true }
        let rules = MaterialProgressRules.bundled
        let markers = row.marker.isEmpty ? [] : [row.marker]
        return rules.locks(source: row.item, map: row.map, markers: markers, progress: progress).isEmpty
            && row.drop.map { rules.locks(drop: $0, progress: progress).isEmpty } != false
    }

    private func proximity(_ map: String) -> Int {
        if map == sources.currentMap { return 2 }
        return currentRegion.map { $0 == regions[map] } == true ? 1 : 0
    }

    func greedy() -> Set<String> {
        var remaining = Set(mapsByItem.keys), selected = Set<String>()
        while !remaining.isEmpty {
            let usedRegions = Set(selected.compactMap { regions[$0] })
            let best = cover.keys.sorted().max { a,b in
                func score(_ map: String) -> (Int, Int, Int, Int) {
                    let hits = remaining.intersection(cover[map, default: []])
                    return (hits.count, proximity(map), usedRegions.contains(regions[map] ?? "") ? 1 : 0,
                            -hits.reduce(0) { $0 + (quality[map]?[$1] ?? 0) })
                }
                return score(a) < score(b)
            }
            guard let best else { break }
            selected.insert(best)
            remaining.subtract(cover[best, default: []])
        }
        return selected
    }

    func optimize(initial: Set<String>) -> (Set<String>, Bool) {
        func score(_ maps: Set<String>) -> (Int, Int, Int, Int) {
            (maps.count, Set(maps.compactMap { regions[$0] }).count, -maps.reduce(0) { $0 + proximity($1) },
             mapsByItem.keys.reduce(0) { total,id in total + (maps.compactMap { quality[$0]?[id] }.min() ?? 0) })
        }
        var best = initial, bestScore = score(initial)
        var explored = Set<Set<String>>()
        let deadline = ContinuousClock.now + .seconds(3)
        var finished = true
        func search(_ chosen: Set<String>, _ remaining: Set<String>) {
            guard finished else { return }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { finished = false; return }
            if remaining.isEmpty {
                let candidate = score(chosen)
                if candidate < bestScore { best = chosen; bestScore = candidate }
                return
            }
            guard chosen.count < best.count, explored.insert(chosen).inserted else { return }
            let maxGain = cover.values.map { remaining.intersection($0).count }.max() ?? 1
            guard chosen.count + (remaining.count + maxGain - 1) / maxGain <= best.count else { return }
            guard let pivot = remaining.sorted().min(by: { mapsByItem[$0, default: []].count < mapsByItem[$1, default: []].count }) else { return }
            for map in mapsByItem[pivot, default: []].sorted() {
                search(chosen.union([map]), remaining.subtracting(cover[map, default: []]))
            }
        }
        search([], Set(mapsByItem.keys))
        return (best, finished)
    }

    func itinerary(maps: Set<String>, proven: Bool) -> ShoppingPlan {
        let available = routeRows.filter { maps.contains($0.map) }
        let shared = Dictionary(grouping: available, by: { [$0.map,$0.action] }).mapValues { Set($0.map(\.item)).count }
        let chosen = Dictionary(grouping: available, by: \.item).compactMap { _, rows in
            rows.min { a,b in
                func key(_ r: FarmSource) -> (Int, Int, Int, String, String, String) {
                    (r.rank, -(shared[[r.map,r.action]] ?? 1), r.x == nil ? 1 : 0, r.map, r.action, r.note)
                }
                return key(a) < key(b)
            }
        }
        let reachableByItem = Dictionary(grouping: reachableRows, by: \.item)
        let sourceChoices = Dictionary(uniqueKeysWithValues: chosen.map { primary in
            let alternatives = reachableByItem[primary.item, default: []].filter { Self.sourceAvailable($0, progress: progress) }
            func priority(_ row: FarmSource) -> (Int, Int, Int, Int, Int, String) {
                let strength = Catalog.monsterConfigurationStrength(row.target)
                let level = switch levelPreference {
                case .none: 0
                case .high: strength.level.map { -$0 } ?? (row.target.hasPrefix("monster:") ? Int.max : 0)
                case .low: strength.level ?? (row.target.hasPrefix("monster:") ? Int.max : 0)
                }
                let hp = levelPreference == .low && strength.level == nil ? strength.hp ?? Int.max : 0
                return (level, hp, -(encounterCounts[row] ?? 0), row.rank,
                        row.x == nil ? 1 : 0, row.map + "/" + row.action)
            }
            // The same monster configuration can spawn at several points on this map.
            func sourceKey(_ row: FarmSource) -> [String] { [row.map, row.method, row.target, row.name] }
            let ranked = [primary] + alternatives.sorted { priority($0) < priority($1) }.filter { $0 != primary }
            let groups = Dictionary(grouping: ranked, by: sourceKey)
            var seen = Set<[String]>()
            let ordered = ranked.compactMap { row -> [FarmSource]? in
                let key = sourceKey(row)
                return seen.insert(key).inserted ? groups[key] : nil
            }
            return (primary.item, ordered)
        })
        var stops = Dictionary(grouping: chosen, by: \.map).compactMap { map, rows -> ShoppingStop? in
            guard let first = rows.first else { return nil }
            var pending = Dictionary(grouping: rows, by: \.action).values.map { $0.sorted { $0.item < $1.item } }
            var ordered: [[FarmSource]] = []
            var previous: FarmSource?
            while !pending.isEmpty {
                func distance(_ r: FarmSource) -> Double {
                    guard let x = r.x, let y = r.y else { return .infinity }
                    return hypot(x - (previous?.x ?? 0), y - (previous?.y ?? 0))
                }
                let i = pending.indices.min {
                    (distance(pending[$0][0]),pending[$0][0].action) < (distance(pending[$1][0]),pending[$1][0].action)
                }!
                let action = pending.remove(at: i)
                previous = action.first
                ordered.append(action)
            }
            let shownRows = ordered.flatMap { action in
                action.flatMap { row in sourceChoices[row.item]?.first ?? [row] }
            }
            let groups = Dictionary(grouping: shownRows, by: ShoppingActivity.key)
            let recommended = ordered.compactMap { $0.first.map(ShoppingActivity.key) }
            var seen = Set<[String]>()
            let keys = (recommended + groups.keys.sorted { $0.lexicographicallyPrecedes($1) })
                .filter { seen.insert($0).inserted }
            let activities = keys.map { ShoppingActivity(id: $0, rows: groups[$0, default: []]) }
            let markers = Set(activities.flatMap(\.details).flatMap(\.markers))
            return ShoppingStop(id: map, region: first.region, place: first.place,
                                activities: activities, markers: markers, recommendedItemCount: rows.count)
        }
        let regionCounts = Dictionary(grouping: stops, by: \.region).mapValues { $0.reduce(0) { $0 + $1.recommendedItemCount } }
        stops.sort {
            (-proximity($0.id), -(regionCounts[$0.region] ?? 0), $0.region, -$0.recommendedItemCount, $0.id)
            < (-proximity($1.id), -(regionCounts[$1.region] ?? 0), $1.region, -$1.recommendedItemCount, $1.id)
        }
        let lockedAlternatives = Set(lockedRows.compactMap { row -> ShoppingAlternative? in
            guard mapsByItem[row.item] == nil else { return nil }
            return .init(item: row.item, target: "map:" + row.map,
                         title: combined(row.region == row.place ? "" : row.region, row.place),
                         note: "地图未解锁", mapLocked: true)
        })
        let alternatives = Set(sources.alternatives).union(lockedAlternatives)
            .sorted { ($0.item,$0.title,$0.target,$0.note) < ($1.item,$1.title,$1.target,$1.note) }
        let known = Set(mapsByItem.keys).union(alternatives.map(\.item))
            .union(sources.purchases.flatMap { $0.items.map(\.id) })
        return ShoppingPlan(purchases: sources.purchases, stops: stops, alternatives: alternatives,
                            exhausted: sources.items.filter { !known.contains($0.id) && sources.exhausted.contains($0.id) },
                            eventBattles: sources.items.filter { !known.contains($0.id) && !sources.exhausted.contains($0.id)
                                && sources.skippedEvents.contains($0.id) },
                            missing: sources.items.filter { !known.contains($0.id) && !sources.exhausted.contains($0.id)
                                && !sources.skippedEvents.contains($0.id) },
                            sourceChoices: sourceChoices, proven: proven)
    }
}
