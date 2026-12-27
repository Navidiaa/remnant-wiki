import Foundation

struct GameBattleSnapshot: Decodable, Equatable, Sendable {
    static let fileName = "battle.json"

    let schema: Int
    let updatedAt: TimeInterval
    let configurations: [Int]

    var isRecent: Bool {
        let age = Date.now.timeIntervalSince1970 - updatedAt
        return (-30...180).contains(age)
    }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= GameLiveExports.maxBytes, let snapshot = try? JSONDecoder().decode(Self.self, from: data),
              snapshot.schema == 1, snapshot.updatedAt.isFinite, snapshot.updatedAt > 0,
              (1...4096).contains(snapshot.configurations.count),
              snapshot.configurations.allSatisfy({ (0...Int(Int16.max)).contains($0) }),
              Set(snapshot.configurations).count == snapshot.configurations.count else { return nil }
        return snapshot
    }

    static func gameFolderBookmark(for folder: URL) throws -> Data {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let save = folder.appendingPathComponent("save", isDirectory: true)
        guard (try? save.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw FolderError.chooseGameFolder
        }
        return try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    enum FolderError: Error { case chooseGameFolder }
}

struct GameMonsterTrackRequest: Encodable, Sendable {
    let id: UUID
    let configuration: Int
    let schema = 1

    init(id: UUID = UUID(), configuration: Int) throws {
        guard (0...Int(Int16.max)).contains(configuration) else { throw TrackError.configuration }
        self.id = id
        self.configuration = configuration
    }

    enum TrackError: LocalizedError {
        case configuration, materials, selectFolder, queueFull

        var errorDescription: String? {
            switch self {
            case .configuration: "这个怪物没有可追踪的游戏配置。"
            case .materials: "没有可同步的素材或怪物，或本次同步的项目过多。"
            case .selectFolder: "请在「存档与战斗同步」中选择本机游戏文件夹，或连接 Mac。"
            case .queueFull: "待导入的追踪已满。请打开游戏并保存一次。"
            }
        }
    }

    func enqueue(folderBookmark: Data) throws {
        try Self.enqueue(self, id: id, folderBookmark: folderBookmark)
    }

    fileprivate static func enqueue<T: Encodable>(_ command: T, id: UUID, folderBookmark: Data) throws {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: folderBookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale), !stale else { throw TrackError.selectFolder }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let save = folder.appendingPathComponent("save", isDirectory: true)
        guard (try? save.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw TrackError.selectFolder
        }
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { url in
            result = Result { try enqueue(command, id: id, in: url) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw TrackError.selectFolder }
        try result.get()
    }

    func enqueue(in gameFolder: URL) throws {
        try Self.enqueue(self, id: id, in: gameFolder)
    }

    fileprivate static func enqueue<T: Encodable>(_ command: T, id: UUID, in gameFolder: URL) throws {
        let manager = FileManager.default
        let folder = gameFolder.appendingPathComponent(".tlr-monster-requests", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let pending = folder.appendingPathComponent(id.uuidString + ".json")
        let receipt = folder.appendingPathComponent(id.uuidString + ".done")
        if manager.fileExists(atPath: pending.path) || manager.fileExists(atPath: receipt.path) { return }

        var count = 0
        let expiry = Date.now.addingTimeInterval(-24 * 60 * 60)
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
        for file in files where UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if file.pathExtension == "json" { count += 1 }
            if file.pathExtension == "done",
               let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               modified < expiry {
                try? manager.removeItem(at: file)
            }
        }
        guard count < 256 else { throw TrackError.queueFull }
        // The game can read only complete JSON requests. Each UUID has one writer.
        try JSONEncoder().encode(command).write(to: pending, options: .atomic)
    }
}

struct GameMaterialTrackRequest: Codable, Sendable {
    static let maxBytes = 64 * 1024
    let id: UUID
    let schema: Int
    let items: [String: [String: Int]]
    let configurations: [Int]
    let monsterMaterials: [String: [String]]?

    init(id: UUID = UUID(), items: [String: [String: Int]], configurations: Set<Int>,
         monsterMaterials: [String: [String]] = [:]) throws {
        self.id = id
        self.schema = 2
        self.items = items
        self.configurations = configurations.sorted()
        self.monsterMaterials = monsterMaterials.isEmpty ? nil : monsterMaterials
        guard isValid else { throw GameMonsterTrackRequest.TrackError.materials }
    }

    var isValid: Bool {
        schema == 2 && (!items.isEmpty || !configurations.isEmpty) && items.count <= 256 && configurations.count <= 256
            && Set(configurations).count == configurations.count
            && configurations.allSatisfy { (0...Int(Int16.max)).contains($0) }
            && (monsterMaterials ?? [:]).allSatisfy { key, materials in
                guard let config = Int(key), String(config) == key, configurations.contains(config) else { return false }
                return (1...256).contains(materials.count) && Set(materials).count == materials.count
                    && materials.allSatisfy { items[$0] != nil }
            }
            && items.allSatisfy { key, goals in
            guard let item = UInt32(key), item > 0, String(item) == key, (1...405).contains(goals.count) else { return false }
            return goals.allSatisfy { source, count in
                guard (1...Int(Int32.max)).contains(count) else { return false }
                if source == "wiki" { return true }
                guard source.hasPrefix("member:"), let member = Int(source.dropFirst("member:".count)) else { return false }
                return (0..<404).contains(member) && source == "member:\(member)"
            }
        }
    }

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maxBytes else { throw GameMonsterTrackRequest.TrackError.materials }
        return data
    }

    func enqueue(folderBookmark: Data) throws {
        _ = try encoded()
        try GameMonsterTrackRequest.enqueue(self, id: id, folderBookmark: folderBookmark)
    }

    func enqueue(in folder: URL) throws {
        guard isValid else { throw GameMonsterTrackRequest.TrackError.materials }
        _ = try encoded()
        try GameMonsterTrackRequest.enqueue(self, id: id, in: folder)
    }
}

struct GameItemAcquisition: Decodable, Equatable, Sendable {
    static let fileName = "acquisition.json"

    struct Item: Decodable, Equatable, Identifiable, Sendable {
        let id: UInt32
        let quantity: Int

        var entryID: String { "item:\(id)" }
    }

    let schema: Int
    let id: UUID
    let updatedAt: TimeInterval
    let items: [Item]

    static func decode(_ data: Data) -> Self? {
        guard data.count <= GameLiveExports.maxBytes, let batch = try? JSONDecoder().decode(Self.self, from: data),
              batch.schema == 1, batch.updatedAt.isFinite, batch.updatedAt > 0,
              (1...512).contains(batch.items.count),
              batch.items.allSatisfy({ $0.id > 0 && $0.quantity > 0 }),
              Set(batch.items.map(\.id)).count == batch.items.count else { return nil }
        return batch
    }
}

struct ItemAcquisitionNotice {
    private(set) var latestBatchID: UUID
    private(set) var items: [GameItemAcquisition.Item]

    init(batch: GameItemAcquisition) {
        latestBatchID = batch.id
        items = batch.items
    }

    mutating func append(_ batch: GameItemAcquisition) {
        guard batch.id != latestBatchID else { return }
        var positions = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
        for item in batch.items {
            if let position = positions[item.id] {
                let (total, overflow) = items[position].quantity.addingReportingOverflow(item.quantity)
                items[position] = .init(id: item.id, quantity: overflow ? .max : total)
            } else {
                positions[item.id] = items.count
                items.append(item)
            }
        }
        latestBatchID = batch.id
    }
}

struct GameLiveExports: Sendable {
    static let maxBytes = 32 * 1024

    var battle: GameBattleSnapshot?
    var acquisition: GameItemAcquisition?

    static func readData(at file: URL) -> Data? {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, (1...maxBytes).contains(size) else { return nil }
        return try? Data(contentsOf: file)
    }

    static func read(folderBookmark: Data) -> Self {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: folderBookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale) else { return Self() }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return Self(battle: coordinatedRead(GameBattleSnapshot.fileName, in: folder).flatMap(GameBattleSnapshot.decode),
                    acquisition: coordinatedRead(GameItemAcquisition.fileName, in: folder).flatMap(GameItemAcquisition.decode))
    }

    private static func coordinatedRead(_ name: String, in folder: URL) -> Data? {
        let file = folder.appendingPathComponent(name, isDirectory: false)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        var data: Data?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: nil) { url in
            data = readData(at: url)
        }
        return data
    }
}
