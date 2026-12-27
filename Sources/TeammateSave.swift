import Foundation
import CryptoKit
import zlib

struct MaterialSaveProgress: Sendable {
    struct EquipmentCount: Sendable {
        var stored = 0
        var equipped = 0
    }

    let snapshotID = UUID()
    let story: Int?
    let maps: SaveMapAccess
    let flags: SaveScriptFlags
    let inventory: [UInt32: Int]?
    var looseWeapons: [UInt32: Int] = [:]
    var ownedAccessories: Set<UInt32> = []
    var ownedEquipment: [UInt32: EquipmentCount] = [:]
    var accessoryRequestMembers: [AccessoryRequests.Member] = []
    var guildTasks: GuildTaskSave.Progress?

    var craftingInventory: [UInt32: Int]? {
        inventory.map { $0.merging(looseWeapons, uniquingKeysWith: +) }
    }
}

private enum SaveInventory {
    static func read(bytes: [UInt8], u32: (Int) -> UInt32) -> [UInt32: Int]? {
        // SAVE v1 stores the shared bag in 12-byte rows. The first key-item
        // row identifies the expected layout independently of its quantity.
        guard u32(0x28640) == 0x880000 else { return nil }
        var items: [UInt32: Int] = [:]
        for offset in stride(from: 0x249ec, to: 0x299d8, by: 12) {
            let quantity = Int(bytes[offset + 4])
            if quantity > 0 { items[u32(offset), default: 0] += quantity }
        }
        return items
    }

    static func weapons(u32: (Int) -> UInt32) -> [UInt32: Int] {
        // The 100 spare weapon records precede the shared item bag.
        var weapons: [UInt32: Int] = [:]
        for offset in stride(from: 0x21b0c, to: 0x249ec, by: 120) {
            let id = u32(offset)
            if id >> 16 == 0x7f { weapons[id, default: 0] += 1 }
        }
        return weapons
    }

    static func accessories(u32: (Int) -> UInt32) -> [UInt32: Int] {
        // Fifty spare accessory records immediately precede the spare weapons.
        var accessories: [UInt32: Int] = [:]
        for offset in stride(from: 0x2197c, to: 0x21b0c, by: 8) {
            let id = u32(offset)
            if id >> 16 == 0x7f { accessories[id, default: 0] += 1 }
        }
        return accessories
    }
}

struct SaveScriptFlags: Sendable {
    private let bytes: Data
    private static let offset = 0x8f74

    init(savedBytes: [UInt8]) {
        bytes = Data(savedBytes[Self.offset..<(Self.offset + 0x5000)])
    }

    var defeatedRareFlags: Set<Int> {
        Set((0..<256).filter { value(bit: true, bank: 8, index: $0) == 1 })
    }

    func value(bit: Bool, bank: Int, index: Int) -> Int? {
        guard (0..<16).contains(bank), (0..<256).contains(index) else { return nil }
        if bit {
            // Four flags occupy the low bits of one 32-bit word.
            let offset = 0x4000 + bank * 0x100 + 4 * (index / 4)
            return Int((bytes[offset] >> (index % 4)) & 1)
        }
        let offset = bank * 0x400 + 4 * index
        let word = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        return Int(Int32(bitPattern: word))
    }
}

struct SaveMapAccess: Sendable {
    private let areas: [String: Bool]
    private let zones: [String: Bool]
    private let story: Int?
    let currentMap: String?
    private let fieldLockedZones: Set<String>

    // worldmap_jump_data assigns these scenes their own selectable entrances.
    private static let separateEntrances = [
        "SBF_0203": "SBV", // 第三之道
        "SBM_0203": "SBR", // 第五之道
        "BDL_0501": "BD2"  // 刀锋之峭壁
    ]

    private static func worldEntry(_ code: String) -> String {
        separateEntrances[code] ?? String(code.prefix { $0 != "_" })
    }

    // The Sacred Lands may be absent from the selection table before their entry event.
    private static let storyEntryByRegion = ["ESB": 7100]
    // The Dragon's Wind dialogue after the Sacred Plain battle opens the route via the Sixth Path.
    private static let storyEntryByMap = ["SBN_0104": 6850]

    // Interior passages checked by the native map scripts (Field_Bool01).
    private static let fieldOpenFlags = [
        "RBC_0102": 137, "RBC_0301": 136, "RBC_0401": 137,
        "GAS_0201": 140, "GAS_0301": 141,
        "UMD_0103": 164, "UMD_0104": 164,
        "NUD_0401": 181, "NUD_0402": 181
    ]

    init(bytes: [UInt8], story: Int?, u32: (Int) -> UInt32) {
        self.story = story
        // SAVE v1 copies the native map-selection table at +0x120 with 0x8c-byte records.
        // The menu tests a selectable mode (1/2) and the low bit of the flags at +0x88.
        let start = 0x120
        let stride = 0x8c
        let count = Int(u32(start - 4))
        var areas: [String: Bool] = [:]
        var zones: [String: Bool] = [:]
        var portalFlags: [String: UInt32] = [:]
        if (1...256).contains(count) {
            for index in 0..<count {
                let row = start + index * stride
                let label = Self.label(bytes[row..<(row + 0x80)])
                let mode = u32(row + 0x80)
                let flags = u32(row + 0x88)
                let variant = u32(row + 0x84)
                let reachable = (mode == 1 || mode == 2) && variant == 0 && flags <= 3 && flags & 1 != 0
                if label.hasPrefix("wm_loca_label_") {
                    areas[String(label.dropFirst("wm_loca_label_".count)).uppercased()] = reachable
                } else if label.hasPrefix("cm_zone_label_") {
                    let code = String(label.dropFirst("cm_zone_label_".count)).uppercased()
                    zones[code] = reachable
                    if code.contains("__"), flags <= 3, variant == 0 { portalFlags[code] = flags }
                }
            }
        }
        // These dungeons also have named city entrances in the same table.
        for (area, portal) in [("UMD", "ERC__UMD"), ("NWD", "NGP__NWD"), ("BHK", "VAL__BHK")] {
            if let flags = portalFlags[portal], flags != 0 { areas[area] = true }
        }
        self.areas = areas
        self.zones = zones
        let scene = Self.label(bytes[0x30..<0xb0]).components(separatedBy: "::")
        currentMap = scene.count == 3 && scene[2].uppercased() != "WLD" && !scene[1].isEmpty
            ? scene[1].uppercased() : nil
        // SAVE v1 copies each script Bool bank as 64 words, with four flags
        // per word. Field_Bool01 is bank 6.
        let fieldBoolOffset = 0xcf74 + 6 * 0x100
        fieldLockedZones = Set(Self.fieldOpenFlags.compactMap { code, index in
            let word = u32(fieldBoolOffset + 4 * (index / 4))
            return word & (1 << (index % 4)) == 0 ? code : nil
        })
    }

    func hasZoneAccessRecord(_ code: String) -> Bool {
        let code = code.uppercased()
        return code == currentMap || zones[code] != nil
    }

    func isLocked(_ code: String) -> Bool {
        let code = code.uppercased()
        let region = Self.worldEntry(code)
        guard !region.isEmpty, code != currentMap else { return false }
        let currentRegion = currentMap.map(Self.worldEntry)
        if Self.separateEntrances[code] != nil, areas[region] != true { return true }
        if region != currentRegion, areas[region] == false { return true }
        if zones[code] == nil, let minimum = Self.storyEntryByMap[code], let story, story < minimum { return true }
        if region != currentRegion, zones[code] == nil, areas[region] == nil,
           let minimum = Self.storyEntryByRegion[region], let story, story < minimum { return true }
        return fieldLockedZones.contains(code) || zones[code] == false
    }

    private static func label(_ bytes: ArraySlice<UInt8>) -> String {
        // SAVE keeps stale data after the UTF-16 terminator, including unpaired surrogates.
        var end = bytes.startIndex
        while end + 1 < bytes.endIndex {
            if bytes[end] == 0 && bytes[end + 1] == 0 { break }
            end += 2
        }
        return String(data: Data(bytes[..<end]), encoding: .utf16LittleEndian) ?? ""
    }
}

struct TeammateSave: Identifiable, Sendable {
    struct Teammate: Identifiable, Sendable {
        let id: Int
        let characterID: Int
        let name: String
        let needs: [Need]
        let skills: SkillProgress
        let details: UnitDetails
    }

    struct UnitDetails: Sendable {
        struct Attribute: Sendable, Identifiable {
            let id: String
            let value, base, level, experience: Int
        }

        struct Equipment: Sendable, Identifiable {
            let id: String
            let itemID, upgradeID: UInt32?
            let materials: [Need]
        }

        let attributes: [Attribute]
        let equipment: [Equipment]
        let physicalAttacks, mysticAttacks: Int

        var equipmentItems: Set<UInt32> {
            Set(equipment.flatMap { [$0.itemID, $0.upgradeID].compactMap { $0 } })
        }

        init(bytes: [UInt8], row: Int, hands: [UInt32?], materials: [[Need]],
             u16: (Int) -> UInt16, u32: (Int) -> UInt32) {
            // The saved layout omits the padding of t_unit_param. Max HP and
            // max AP use wider fields, while all base values are fixed point.
            attributes = [("HP", 14), ("AP", 25), ("力量", 40), ("智力", 48), ("速度", 56), ("UA", 64)]
                .map { label, offset in
                    let start = row + offset
                    let wide = offset < 40
                    return Attribute(id: label,
                                     value: wide ? Int(u16(start + 9)) : Int(bytes[start + 7]),
                                     base: (wide ? Int(u32(start + 5)) : Int(u16(start + 5))) / 100,
                                     level: Int(bytes[start + 4]), experience: Int(u32(start)))
                }
            func equipmentID(at offset: Int) -> UInt32? {
                let item = u32(row + offset)
                return item >> 16 == 0x7f ? item : nil
            }
            equipment = [("主手", 0xf9), ("副手", 0x102)].enumerated().map { hand, slot in
                let target = equipmentID(at: slot.1)
                return Equipment(id: slot.0, itemID: hands[hand],
                                 upgradeID: target == hands[hand] ? nil : target, materials: materials[hand])
            } + [("饰品一", 131), ("饰品二", 135), ("专用饰品", 139)].map { label, offset in
                Equipment(id: label, itemID: equipmentID(at: offset), upgradeID: nil, materials: [])
            }
            physicalAttacks = Int(u32(row + 0x13d))
            mysticAttacks = Int(u32(row + 0x141))
        }
    }

    struct Need: Identifiable, Sendable {
        let itemID: UInt32
        let held: Int
        let target: Int

        var id: String { "item:\(itemID)" }
        var missing: Int { max(0, target - held) }
    }

    let id: Int
    let date: Date
    let progress: MaterialSaveProgress
    let guildTasks: GuildTaskSave.Progress?
    let sideQuestProgress: SideQuestSave.Progress?
    let skillSquads: [[Teammate]]
    var party: [PartySquad] = []
    var fingerprint = Data()
    var partyUnitLimit = 0
    var partySquadLimit = 0
    var partyLeaderLimit = 0
    var partyLeaders: Set<Int> = []
    var partyForcedSquads: Set<Int> = []
    let skillReserves: [Teammate]
    static let squadTitles = ["小队一", "小队二", "小队三", "小队四", "小队五"]
    var squads: [[Teammate]] { skillSquads.map { $0.filter { $0.id != 0 } } }
    var reserves: [Teammate] { skillReserves.filter { $0.id != 0 } }

    var teammates: [Teammate] { squads.flatMap { $0 } + reserves }

    var missingQuantitiesByItem: [String: [Int: Int]] {
        var quantities: [String: [Int: Int]] = [:]
        for teammate in teammates {
            for need in teammate.needs where need.missing > 0 {
                quantities[need.id, default: [:]][teammate.id] = need.missing
            }
        }
        return quantities
    }

    var teammateNamesByMissingItem: [String: [String]] {
        var names: [String: [String]] = [:]
        for teammate in teammates {
            for need in teammate.needs where need.missing > 0 {
                if !names[need.id, default: []].contains(teammate.name) {
                    names[need.id, default: []].append(teammate.name)
                }
            }
        }
        return names
    }

    var label: String { id == 0 ? "自动存档" : String(format: "%02d 号存档", id) }

    static let characterNames: [Int: String] = {
        guard let url = Bundle.main.url(forResource: "SaveCharacterNames", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let names = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: names.compactMap { key, name in Int(key).map { ($0, name) } })
    }()

    // Switch SAVE v1 stores the unit table as packed rows. Runtime-only
    // alignment bytes are omitted, so these offsets differ from t_unit_param.
    private static let size = 1_736_320
    // Main's SAVE v1 script integer block starts at 0x8f74. Guild tasks use flag 0.
    private static let storyProgressOffset = 0x8f74
    static let folderBookmarkKey = "wiki.teammates.saveFolder"
    private static let squadTable = 0x29c78
    private static let squadStride = 0x54
    private static let squadCount = 5
    private static let squadCapacity = 5
    private static let unitTable = 0x419cc
    private static let unitStride = 0x1a4
    private static let heldOffset = 0xd0
    private static let needsOffsets = [0x10f, 0x128]

    static func decode(_ compressed: Data, slot: Int, modified: Date) throws -> Self {
        guard !compressed.isEmpty, compressed.count <= 2 * 1024 * 1024 else { throw ReadError.invalidSave }
        var bytes = [UInt8](repeating: 0, count: size)
        var length = uLongf(size)
        let status = compressed.withUnsafeBytes { input in
            uncompress(&bytes, &length, input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count))
        }
        guard status == Z_OK, length == size, bytes.prefix(4).elementsEqual("SAVE".utf8),
              bytes[4..<8].elementsEqual([1, 0, 0, 0])
        else { throw ReadError.invalidSave }

        func u16(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(u16(offset)) | (UInt32(u16(offset + 2)) << 16)
        }
        func counts(start: Int, count: Int, deficits: Bool) -> [UInt32: Int] {
            var quantities: [UInt32: Int] = [:]
            for index in 0..<count {
                let offset = start + index * 5
                let key = u32(offset)
                if [0x7f, 0x88, 0x89, 0x8a, 0x8b].contains(key >> 16) {
                    let quantity = Int(Int8(bitPattern: bytes[offset + 4]))
                    quantities[key, default: 0] += deficits ? quantity : max(0, quantity)
                }
            }
            return quantities
        }

        let looseAccessories = SaveInventory.accessories(u32: u32)
        var ownedAccessories = Set(looseAccessories.keys)
        var ownedEquipment: [UInt32: MaterialSaveProgress.EquipmentCount] = [:]
        var equippedWeaponRecords = Set<UInt16>()
        var accessoryRequestMembers: [AccessoryRequests.Member] = []
        let teammates = (0..<404).compactMap { index -> Teammate? in // Row zero is Rush.
            let row = unitTable + index * unitStride
            guard bytes[row + 1] == 1 else { return nil } // km_is_party_member
            // Equipped accessories are composite item IDs in the packed unit record.
            for offset in [131, 135, 139] {
                let item = u32(row + offset)
                if item >> 16 == 0x7f {
                    ownedAccessories.insert(item)
                    ownedEquipment[item, default: .init()].equipped += 1
                }
            }
            let character = Int(u16(row + 4))
            let name = characterNames[character] ?? "未收录队友"
            if index != 0, characterNames[character] != nil {
                // Saved battle-PC record ID and cultivation focus, followed
                // independently from the current position in the roster.
                accessoryRequestMembers.append(.init(unitID: index, name: name, battlePC: Int(u16(row + 6)),
                    focus: Int(bytes[row + 0x13c]), equipped: [131, 135, 139].map { Int(u32(row + $0)) }))
            }
            let held = counts(start: row + heldOffset, count: 8, deficits: false)
            let byHand = needsOffsets.map { counts(start: row + $0, count: 4, deficits: true) }
            let deficits = byHand.reduce(into: [UInt32: Int]()) { totals, hand in
                totals.merge(hand, uniquingKeysWith: +)
            }
            let needs = deficits.sorted { $0.key < $1.key }.compactMap { item, deficit -> Need? in
                let owned = max(0, held[item, default: 0])
                let target = owned + deficit
                guard target > 0 else { return nil }
                return Need(itemID: item, held: owned, target: target)
            }
            let skills = SkillProgress(bytes: bytes, unit: row, u16: u16, u32: u32)
            for (offset, item) in zip(SkillProgress.equippedHandOffsets, skills.equippedHands) {
                if let item, equippedWeaponRecords.insert(u16(row + offset)).inserted {
                    ownedEquipment[item, default: .init()].equipped += 1
                }
            }
            let handMaterials = byHand.map { hand in
                hand.sorted { $0.key < $1.key }.compactMap { item, deficit -> Need? in
                    guard deficit > 0 else { return nil }
                    return Need(itemID: item, held: 0, target: deficit)
                }
            }
            return Teammate(id: index, characterID: character, name: name, needs: needs, skills: skills,
                            details: UnitDetails(bytes: bytes, row: row, hands: skills.equippedHands,
                                                 materials: handMaterials, u16: u16, u32: u32))
        }

        // Each saved union lists five unit row indices in formation order.
        // Empty slots use 0xffff. Recruited units outside the unions are reserves.
        var unassigned = Dictionary(uniqueKeysWithValues: teammates.map { ($0.id, $0) })
        let squads = (0..<squadCount).map { squad in
            let start = squadTable + squad * squadStride
            return (0..<squadCapacity).compactMap { position in
                unassigned.removeValue(forKey: Int(u16(start + position * 2)))
            }
        }
        let reserves = teammates.filter { unassigned[$0.id] != nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let recorded = DateComponents(year: 2000 + Int(bytes[0x21]), month: Int(bytes[0x22]),
                                      day: Int(bytes[0x23]), hour: Int(bytes[0x24]),
                                      minute: Int(bytes[0x25]), second: Int(bytes[0x26]))
        let fields: Set<Calendar.Component> = [.year, .month, .day, .hour, .minute, .second]
        let timestamp = calendar.date(from: recorded).flatMap { date in
            calendar.dateComponents(fields, from: date) == recorded ? date : nil
        }
        let storyValue = Int(Int32(bitPattern: u32(storyProgressOffset)))
        let story = storyValue >= 0 ? storyValue : nil
        let inventory = SaveInventory.read(bytes: bytes, u32: u32)
        let looseWeapons = inventory == nil ? [:] : SaveInventory.weapons(u32: u32)
        for (item, count) in (inventory ?? [:]) where item >> 16 == 0x7f {
            ownedEquipment[item, default: .init()].stored += count
        }
        for storage in [looseWeapons, looseAccessories] {
            for (item, count) in storage { ownedEquipment[item, default: .init()].stored += count }
        }
        var progress = MaterialSaveProgress(story: story,
                                            maps: SaveMapAccess(bytes: bytes, story: story, u32: u32),
                                            flags: SaveScriptFlags(savedBytes: bytes), inventory: inventory,
                                            looseWeapons: looseWeapons,
                                            ownedAccessories: ownedAccessories,
                                            ownedEquipment: ownedEquipment,
                                            accessoryRequestMembers: accessoryRequestMembers)
        let guildTasks = GuildTaskSave.read(bytes: bytes, story: progress.story, bag: inventory, unitTable: unitTable,
                                           unitStride: unitStride, heldOffset: heldOffset, u16: u16, u32: u32)
        progress.guildTasks = guildTasks
        return Self(id: slot, date: timestamp ?? modified, progress: progress,
                    guildTasks: guildTasks,
                    sideQuestProgress: SideQuestSave.read(progress: progress,
                                                          recruited: Set(teammates.filter { $0.id != 0 }.map(\.characterID)), u32: u32),
                    skillSquads: squads, party: PartySquad.read(bytes), fingerprint: LANSaveTransport.version(of: compressed),
                    partyUnitLimit: Int(bytes[0x299da]), partySquadLimit: Int(bytes[0x299d8]),
                    partyLeaderLimit: Int(bytes[0x299db]),
                    partyLeaders: Set(teammates.filter { bytes[unitTable+$0.id*unitStride+2] == 1 }.map(\.id)),
                    partyForcedSquads: Set((0..<5).filter { bytes[squadTable + squadStride*$0 + 70] != 0 }),
                    skillReserves: reserves)
    }

    struct FolderContents: Sendable {
        let saves: [TeammateSave]
        let unreadable: Int
        let bookmark: Data
    }

    static func readLANSnapshot(_ data: Data) throws -> [TeammateSave] {
        let files = try PropertyListDecoder().decode([LANSaveTransport.SaveFile].self, from: data)
        let saves = files.compactMap { file in
            guard (0..<100).contains(file.slot) else { return nil as TeammateSave? }
            return try? decode(file.data, slot: file.slot, modified: file.modified)
        }
        guard !saves.isEmpty else { throw files.isEmpty ? LANSaveTransport.SyncError.noSaves : ReadError.invalidSave }
        return saves.sorted(by: newestFirst)
    }

    private static func newestFirst(_ left: TeammateSave, _ right: TeammateSave) -> Bool {
        left.date == right.date ? left.id < right.id : left.date > right.date
    }

    static func read(folderBookmark: Data) throws -> FolderContents {
        var stale = false
        let folder = try URL(resolvingBookmarkData: folderBookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let manager = FileManager.default
        let nested = folder.appendingPathComponent("save", isDirectory: true)
        let directory = manager.fileExists(atPath: nested.path) ? nested : folder
        var coordinationError: NSError?
        var result: Result<FolderContents, Error>?
        let bookmark = stale ? (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) : nil
        NSFileCoordinator().coordinate(readingItemAt: directory, options: [], error: &coordinationError) { url in
            result = Result {
                let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
                let children = try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
                var saves: [TeammateSave] = []
                var unreadable = 0
                for child in children {
                    guard let slot = LANSaveTransport.SaveFile.slot(named: child.lastPathComponent) else { continue }
                    do {
                        let values = try child.resourceValues(forKeys: keys)
                        guard values.isRegularFile == true, let size = values.fileSize, size <= 2 * 1024 * 1024
                        else { throw ReadError.invalidSave }
                        saves.append(try decode(Data(contentsOf: child), slot: slot, modified: values.contentModificationDate ?? .distantPast))
                    } catch {
                        unreadable += 1
                    }
                }
                if saves.isEmpty { throw unreadable == 0 ? ReadError.noSaves : ReadError.invalidSave }
                saves.sort(by: newestFirst)
                return FolderContents(saves: saves, unreadable: unreadable, bookmark: bookmark ?? folderBookmark)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ReadError.noSaves }
        return try result.get()
    }

    static func updateBattleRank(slot: Int, to battleRank: Int, folderBookmark: Data) throws {
        guard (0..<100).contains(slot), (0...Int(UInt16.max)).contains(battleRank) else {
            throw SaveEditError.invalidValue
        }
        var stale = false
        let folder = try URL(resolvingBookmarkData: folderBookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let nested = folder.appendingPathComponent("save", isDirectory: true)
        let directory = FileManager.default.fileExists(atPath: nested.path) ? nested : folder
        let file = directory.appendingPathComponent(String(format: "savegame%02d", slot))
        var coordinationError: NSError?
        var operationError: Error?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { coordinatedURL in
            do {
                let original = try Data(contentsOf: coordinatedURL)
                guard !original.isEmpty, original.count <= 2 * 1024 * 1024 else { throw ReadError.invalidSave }
                var bytes = [UInt8](repeating: 0, count: size)
                var length = uLongf(size)
                var inputLength = uLong(original.count)
                let status = original.withUnsafeBytes { input in
                    uncompress2(&bytes, &length, input.bindMemory(to: Bytef.self).baseAddress, &inputLength)
                }
                guard status == Z_OK, length == size, Int(inputLength) == original.count,
                      bytes.prefix(4).elementsEqual("SAVE".utf8), bytes[4..<8].elementsEqual([1, 0, 0, 0]),
                      UInt32(bytes[8]) | (UInt32(bytes[9]) << 8) | (UInt32(bytes[10]) << 16) | (UInt32(bytes[11]) << 24) == UInt32(size),
                      Array(Insecure.SHA1.hash(data: Data(bytes[32...]))) == Array(bytes[12..<32])
                else { throw ReadError.invalidSave }

                // GuildTaskSave reads BR as a UInt16 at 0x299d8 + 5.
                let offset = 0x299d8 + 5
                bytes[offset] = UInt8(battleRank & 0xff)
                bytes[offset + 1] = UInt8((battleRank >> 8) & 0xff)
                let date = Calendar(identifier: .gregorian).dateComponents(
                    [.year, .month, .day, .hour, .minute, .second], from: .now)
                bytes.replaceSubrange(32..<39, with: [slot, (date.year ?? 2000) - 2000,
                    date.month ?? 1, date.day ?? 1, date.hour ?? 0, date.minute ?? 0, date.second ?? 0]
                    .map { UInt8(clamping: $0) })
                bytes.replaceSubrange(12..<32, with: Array(Insecure.SHA1.hash(data: Data(bytes[32...]))) )
                var compressed = [UInt8](repeating: 0, count: Int(compressBound(uLong(size))))
                var compressedLength = uLongf(compressed.count)
                let compressStatus = bytes.withUnsafeBytes { input in
                    compress(&compressed, &compressedLength, input.bindMemory(to: Bytef.self).baseAddress, uLong(size))
                }
                guard compressStatus == Z_OK else { throw SaveEditError.compressionFailed }
                let updated = Data(compressed.prefix(Int(compressedLength)))
                guard try decode(updated, slot: slot, modified: Date()).guildTasks?.battleRank == battleRank,
                      Array(Insecure.SHA1.hash(data: Data(bytes[32...]))) == Array(bytes[12..<32]) else {
                    throw SaveEditError.compressionFailed
                }

                let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
                    + "-" + String(UUID().uuidString.prefix(8))
                let backup = coordinatedURL.deletingLastPathComponent()
                    .appendingPathComponent("\(coordinatedURL.lastPathComponent).br-backup-\(stamp)")
                try original.write(to: backup, options: .atomic)
                try updated.write(to: coordinatedURL, options: .atomic)
            } catch {
                operationError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let operationError { throw operationError }
    }

    enum SaveEditError: LocalizedError {
        case invalidValue, compressionFailed

        var errorDescription: String? {
            switch self {
            case .invalidValue: "BR 必须是 0 到 65535 之间的整数。"
            case .compressionFailed: "存档压缩失败，原存档没有被覆盖。"
            }
        }
    }

    enum ReadError: LocalizedError {
        case noSaves, invalidSave

        var errorDescription: String? {
            switch self {
            case .noSaves: "这个文件夹没有找到游戏存档。请在游戏内保存一次，再选择游戏文件夹。"
            case .invalidSave: "存档无法读取。请选择《最后的神迹》Switch 重制版的有效存档文件夹。"
            }
        }
    }
}
