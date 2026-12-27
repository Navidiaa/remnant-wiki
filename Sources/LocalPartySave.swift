import CryptoKit
import Foundation
import zlib

enum LocalPartySave {
    static var canRefresh: Bool {
        WikiHasPartyProgram() && Bundle.main.url(forResource: "party-runtime", withExtension: "bin",
                                                subdirectory: "Walkthrough") != nil
    }

    private static let size = 1_736_320
    private static let squadsOffset = 0x29c6c
    private static let unitsOffset = 0x419cc

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private static func require(_ valid: Bool, _ message: String) throws {
        if !valid { throw Problem(message) }
    }

    private static func word(_ data: [UInt8], _ offset: Int) -> Int {
        Int(data[offset]) | Int(data[offset + 1]) << 8
    }

    private static func put(_ data: inout [UInt8], _ value: Int, at offset: Int) {
        data[offset] = UInt8(truncatingIfNeeded: value)
        data[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    }

    static func write(_ command: PartyWriteRequest, bookmark: Data) throws -> PartyWriteReply {
        try require(!bookmark.isEmpty, "请选择 iPhone 上的游戏存档文件夹。")
        guard canRefresh, let rules = PartyRules.game,
              let runtime = Bundle.main.url(forResource: "party-runtime", withExtension: "bin", subdirectory: "Walkthrough") else {
            throw Problem("此构建未包含本机编队计算资料。可以保存预设，原存档不会被修改。")
        }
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let fm = FileManager.default
        let nested = folder.appendingPathComponent("save", isDirectory: true)
        let directory = fm.fileExists(atPath: nested.path) ? nested : folder
        var coordinationError: NSError?
        var result: Result<PartyWriteReply, Error>?
        let coordinator = NSFileCoordinator()
        if command.target == nil {
            coordinator.coordinate(readingItemAt: directory, options: [], error: &coordinationError) {
                url in result = Result { try process(command, in: url, rules: rules, runtime: runtime) }
            }
        } else {
            coordinator.coordinate(writingItemAt: directory, options: [], error: &coordinationError) {
                url in result = Result { try process(command, in: url, rules: rules, runtime: runtime) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Problem("无法打开本机存档目录。") }
        return try result.get()
    }

    private static func process(_ command: PartyWriteRequest, in folder: URL, rules: PartyRules,
                                runtime: URL) throws -> PartyWriteReply {
        let fm = FileManager.default
        func slotURL(_ slot: Int) -> URL { folder.appendingPathComponent(String(format: "savegame%02d", slot)) }
        try require((0..<100).contains(command.source), "源存档槽无效。")
        let source = slotURL(command.source)
        let packed = try readPacked(source)
        try require(LANSaveTransport.version(of: packed) == command.fingerprint, "源存档已变化，请刷新后重新预览。")
        var raw = try decode(packed)
        let original = PartySquad.read(raw)
        try validate(command.squads, original: original, raw: raw, rules: rules)
        guard let target = command.target else { return PartyWriteReply(slot: command.source, message: "可原地保存") }
        try require(command.overwriteSource == true && target == command.source, "目标槽须为原存档。")

        let tables = try Data(contentsOf: runtime, options: .mappedIfSafe)
        var baseline = raw
        try refresh(&baseline, tables: tables, cleared: Array(repeating: 0, count: 5))
        try require(baseline == raw, "这份存档的编队属性与本机版本不同，请保留预设或通过 Mac 局域网保存。")

        let active = Set(command.squads.flatMap(\.slots).compactMap { $0 })
        for member in original.flatMap(\.slots).compactMap({ $0 }) where !active.contains(member) {
            raw[unitsOffset + member * 420 + 8] = 255
        }
        let cleared: [UInt8] = command.squads.enumerated().map { i, squad in
            let row = squadsOffset + i * 84
            let enabled = squad.slots.contains { $0 != nil }
            raw[row] = enabled ? 1 : 0
            if enabled { put(&raw, squad.formation, at: row + 8) }
            for (position, member) in squad.slots.enumerated() {
                put(&raw, member ?? 65535, at: row + 12 + position * 2)
                if let member { raw[unitsOffset + member * 420 + 8] = UInt8(i) }
            }
            return !enabled && original[i].slots.contains { $0 != nil } ? 1 : 0
        }
        try refresh(&raw, tables: tables, cleared: cleared)
        try require(zip(PartySquad.read(raw), command.squads).allSatisfy { actual, requested in
            actual.slots == requested.slots && (actual.slots.allSatisfy { $0 == nil } || actual.formation == requested.formation)
        }, "重新读出的阵容与草稿不一致。")
        let date = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: .now)
        raw.replaceSubrange(32..<39, with: [target, (date.year ?? 2000) - 2000, date.month ?? 1,
                                           date.day ?? 1, date.hour ?? 0, date.minute ?? 0, date.second ?? 0]
            .map { UInt8(clamping: $0) })
        raw.replaceSubrange(12..<32, with: Array(Insecure.SHA1.hash(data: Data(raw[32...]))))
        let output = try encode(raw)
        try require(try decode(output) == raw, "新存档校验失败。")

        let temporary = folder.appendingPathComponent(".wiki-party-\(command.id.uuidString)")
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temporary) }
        let staged = temporary.appendingPathComponent("slot")
        try output.write(to: staged)
        let sidecars = folder.appendingPathComponent(".tlr-mod", isDirectory: true)
        let sourceHash = hexDigest(packed)
        let targetHash = hexDigest(output)
        var published: [(url: URL, previous: Data?)] = []
        do {
            try require(LANSaveTransport.version(of: try readPacked(source)) == command.fingerprint, "源存档已变化，请重新预览。")
            let backup = folder.appendingPathComponent("\(source.lastPathComponent).party-backup-\(UUID().uuidString)")
            try packed.write(to: backup, options: .atomic)
            for kind in ["tracking", "bestiary"] {
                let prior = sidecars.appendingPathComponent(String(format: "%@-%02d.json", kind, command.source))
                guard let data = try? Data(contentsOf: prior),
                      var sidecar = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      sidecar["slot"] as? Int == command.source, sidecar["sha256"] as? String == sourceHash else { continue }
                sidecar["slot"] = target
                sidecar["sha256"] = targetHash
                let destination = sidecars.appendingPathComponent(String(format: "%@-%02d.json", kind, target))
                let payload = try JSONSerialization.data(withJSONObject: sidecar)
                let previous = try fm.fileExists(atPath: destination.path) ? Data(contentsOf: destination) : nil
                try data.write(to: backup.appendingPathExtension(kind), options: .atomic)
                try payload.write(to: destination, options: .atomic)
                published.append((destination, previous))
            }
            try require(LANSaveTransport.version(of: try readPacked(source)) == command.fingerprint, "源存档已变化，请重新预览。")
            _ = try fm.replaceItemAt(source, withItemAt: staged)
        } catch {
            for (file, previous) in published {
                if let previous { try? previous.write(to: file, options: .atomic) }
                else { try? fm.removeItem(at: file) }
            }
            throw error
        }
        return PartyWriteReply(slot: target, message: "已保存到原存档并保留备份。请重新启动游戏并读取原槽。")
    }

    private static func refresh(_ raw: inout [UInt8], tables: Data, cleared: [UInt8]) throws {
        let saveSize = raw.count
        var failure: UInt64 = 0
        let refreshed = raw.withUnsafeMutableBufferPointer { save in
            tables.withUnsafeBytes { bytes in
                WikiRefreshParty(save.baseAddress, saveSize, bytes.bindMemory(to: UInt8.self).baseAddress,
                                 tables.count, cleared, &failure)
            }
        }
        try require(refreshed, "这套编队的属性计算未通过校验。请保留预设，或通过 Mac 局域网另存。")
    }

    private static func readPacked(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        try require(info.isRegularFile == true && info.fileSize.map { (1...2_097_152).contains($0) } == true,
                    "源存档格式不正确。")
        return try Data(contentsOf: url)
    }

    private static func hexDigest(_ data: Data) -> String {
        LANSaveTransport.version(of: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func decode(_ packed: Data) throws -> [UInt8] {
        var raw = [UInt8](repeating: 0, count: size)
        var length = uLongf(size)
        var input = uLong(packed.count)
        let status = packed.withUnsafeBytes {
            uncompress2(&raw, &length, $0.bindMemory(to: UInt8.self).baseAddress, &input)
        }
        try require(status == Z_OK && length == size && input == packed.count && raw.prefix(8) == [83,65,86,69,1,0,0,0] &&
                    word(raw, 8) + (word(raw, 10) << 16) == size &&
                    Array(Insecure.SHA1.hash(data: Data(raw[32...]))) == Array(raw[12..<32]), "源存档版本或校验不匹配。")
        return raw
    }

    private static func encode(_ raw: [UInt8]) throws -> Data {
        var length = compressBound(uLong(raw.count))
        var result = [UInt8](repeating: 0, count: Int(length))
        let status = compress(&result, &length, raw, uLong(raw.count))
        try require(status == Z_OK, "无法压缩新存档。")
        return Data(result.prefix(Int(length)))
    }

    private static func validate(_ squads: [PartySquad], original: [PartySquad],
                                 raw: [UInt8], rules: PartyRules) throws {
        try require(squads.count == 5 && squads.allSatisfy { $0.slots.count == 5 }, "站位格式不正确。")
        let bag = Set(stride(from: 0x249ec, to: 0x299d8, by: 12).filter { raw[$0 + 4] != 0 }.map {
            UInt32(word(raw, $0)) | UInt32(word(raw, $0 + 2)) << 16
        })
        // Special guests use a different save representation from recruited units.
        try require(original.flatMap(\.slots).compactMap { $0 }.allSatisfy { $0 < 404 }, "当前剧情有特殊队员，请通过 Mac 核对该存档。")
        var seen = Set<Int>()
        var leaders = 0
        for i in squads.indices {
            let squad = squads[i]
            if raw[squadsOffset + i * 84 + 82] != 0 {
                try require(squad == original[i], "剧情固定小队无法更改。")
            }
            let members = squad.slots.compactMap { $0 }
            if members.isEmpty { continue }
            try require(i < Int(raw[0x299d8]) && squad.slots[0] != nil, "请在已开放的小队中设置队长。")
            var characters = [Int]()
            for member in members {
                try require((0..<404).contains(member) && seen.insert(member).inserted, "存在重复或无效的队员。")
                let row = unitsOffset + member * 420
                try require(raw[row + 1] == 1 && (raw[row + 8] < 5 || raw[row + 8] == 255), "这名队员当前不能编入小队。")
                let canLead = raw[row + 2] == 1
                if member == squad.slots[0] { try require(canLead, "所选角色无法担任队长。") }
                if canLead { leaders += 1 }
                characters.append(word(raw, row + 4))
            }
            guard let tier = rules.tier(squad.formation), bag.contains(tier.scroll) else {
                throw Problem("阵型尚未解锁，请重新选择。")
            }
            var totals = Array(repeating: 0, count: 13)
            for character in characters {
                guard let traits = rules.traits[character], traits.count == totals.count else {
                    throw Problem("这名队员的阵型条件尚未收录。")
                }
                totals = zip(totals, traits).map(+)
            }
            try require(zip(totals, tier.needs).allSatisfy { $0 >= $1 }, "阵型等级尚未解锁，请重新选择。")
        }
        try require(!seen.isEmpty && seen.count <= Int(raw[0x299da]) && leaders <= Int(raw[0x299db]),
                    "人数超过当前剧情上限，或没有出战队员。")
    }
}
