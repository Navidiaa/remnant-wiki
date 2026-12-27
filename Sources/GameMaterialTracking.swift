import Foundation

struct GameMaterialTracking: Codable, Equatable, Sendable {
    struct Item: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let name: String
        let missing: Int?

        var shoppingItem: ShoppingItem {
            ShoppingItem(id: "item:" + id, name: name, quantity: missing ?? 0,
                         unknown: missing == nil, done: missing == 0)
        }
    }

    let schema: Int
    let updatedAt: TimeInterval
    let items: [Item]

    var date: Date { Date(timeIntervalSince1970: updatedAt) }

    static func decode(_ data: Data) throws -> Self {
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.schema == 1, snapshot.updatedAt.isFinite, snapshot.updatedAt > 0,
              snapshot.items.count <= 8192 else { throw ReadError.invalidSnapshot }
        var seen = Set<String>()
        for item in snapshot.items {
            guard let id = Int32(item.id), id > 0, String(id) == item.id,
                  seen.insert(item.id).inserted, !item.name.isEmpty,
                  item.missing.map({ $0 >= 0 }) ?? true
            else { throw ReadError.invalidSnapshot }
        }
        return snapshot
    }

    static func read(bookmark: Data) throws -> (snapshot: Self, bookmark: Data, containsSave: Bool) {
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let direct = folder.appendingPathComponent("tracking.json", isDirectory: false)
        let nested = folder.appendingPathComponent("素材追踪", isDirectory: true)
            .appendingPathComponent("tracking.json", isDirectory: false)
        let file = FileManager.default.fileExists(atPath: direct.path) ? direct : nested
        let saveDirectory = folder.appendingPathComponent("save", isDirectory: true)
        let containsSave = (try? saveDirectory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        var coordinationError: NSError?
        var result: Result<Self, Error>?
        NSFileCoordinator().coordinate(readingItemAt: file, options: [], error: &coordinationError) { url in
            result = Result {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let size, size <= 2 * 1024 * 1024 else { throw ReadError.invalidSnapshot }
                return try decode(Data(contentsOf: url))
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ReadError.invalidSnapshot }
        let snapshot = try result.get()
        let refreshed = stale ? (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)) : nil
        return (snapshot, refreshed ?? bookmark, containsSave)
    }

    static func bookmark(for folder: URL) throws -> Data {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        return try folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private enum ReadError: Error {
        case invalidSnapshot
    }
}
