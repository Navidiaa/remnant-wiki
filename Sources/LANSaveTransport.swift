import CryptoKit
import Foundation
import Network

enum LANSaveTransport {
    static let serviceType = "_remnant-save._tcp"
    static let directPort: NWEndpoint.Port = 37652
    static let requestSize = 60
    static let maxFrameSize = 212 * 1024 * 1024
    static let maxSaveSize = 2 * 1024 * 1024
    private static let requestContext = Data("Remnant Save request v1".utf8)
    private static let trackingRequestContext = Data("Remnant Save request v2".utf8)
    private static let monsterRequestContext = Data("Remnant Save monster tracking v1".utf8)
    private static let materialHeaderContext = Data("Remnant Save material tracking header v1".utf8)
    private static let materialBodyContext = Data("Remnant Save material tracking body v1".utf8)
    private static let responseContext = Data("Remnant Save response v1".utf8)

    struct SaveFile: Codable, Sendable {
        let slot: Int
        let modified: Date
        let data: Data

        static func slot(named name: String) -> Int? {
            guard name.hasPrefix("savegame"), let slot = Int(name.dropFirst(8)), (0..<100).contains(slot),
                  name == String(format: "savegame%02d", slot) else { return nil }
            return slot
        }
    }

    struct Snapshot: Codable, Sendable {
        let saves: Data
        let tracking: Data?
        let battle: Data?
        let acquisition: Data?
    }

    enum SyncError: LocalizedError {
        case pairingCode, unavailable, incomplete, invalidFrame, noSaves, trackUnavailable

        var errorDescription: String? {
            switch self {
            case .pairingCode: "配对码格式不正确。"
            case .unavailable: "未连接到 Mac。确认同步服务已启动，并允许图鉴访问本地网络。隔着路由器时，可填写 Mac 共享网络的地址。"
            case .incomplete: "存档传输中断，稍后自动重试。"
            case .invalidFrame: "收到的存档数据无法验证。"
            case .noSaves: "Mac 上没有可读取的已保存存档。"
            case .trackUnavailable: "Mac 未确认收到追踪请求。请检查图鉴同步服务是否已更新、Mac 时间是否正确，再重试。"
            }
        }
    }

    struct Pairing: Sendable {
        let secret: Data

        init(code: String) throws {
            let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let secret = Data(base64Encoded: code), secret.count == 32 else { throw SyncError.pairingCode }
            self.secret = secret
        }

        var name: String {
            "Remnant Save " + SHA256.hash(data: secret).prefix(6).map { String(format: "%02x", $0) }.joined()
        }
        fileprivate var key: SymmetricKey { SymmetricKey(data: secret) }
    }

    static func version(of bytes: Data) -> Data { Data(SHA256.hash(data: bytes)) }

    static func directEndpoint(host: String) -> NWEndpoint {
        .hostPort(host: NWEndpoint.Host(host), port: directPort)
    }

    static func request(version: Data?, pairing: Pairing, includesTracking: Bool) throws -> Data {
        try seal(version ?? Data(repeating: 0, count: 32), pairedWith: pairing,
                 context: includesTracking ? trackingRequestContext : requestContext)
    }

    static func requestedVersion(_ request: Data, pairing: Pairing) throws -> (version: Data, includesTracking: Bool) {
        if let version = try? open(request, pairedWith: pairing, context: trackingRequestContext) { return (version, true) }
        return (try open(request, pairedWith: pairing, context: requestContext), false)
    }

    static func trackRequest(_ command: GameMonsterTrackRequest, pairing: Pairing, date: Date = .now) throws -> Data {
        var bytes = withUnsafeBytes(of: command.id.uuid) { Data($0) }
        let timestamp = UInt64(max(0, date.timeIntervalSince1970)).bigEndian
        let configuration = UInt64(command.configuration).bigEndian
        bytes.append(withUnsafeBytes(of: timestamp) { Data($0) })
        bytes.append(withUnsafeBytes(of: configuration) { Data($0) })
        return try seal(bytes, pairedWith: pairing, context: monsterRequestContext)
    }

    static func requestedMonster(_ frame: Data, pairing: Pairing, date: Date = .now) throws -> GameMonsterTrackRequest? {
        guard let bytes = try? open(frame, pairedWith: pairing, context: monsterRequestContext) else { return nil }
        guard bytes.count == 32 else { throw SyncError.invalidFrame }
        let timestamp = bytes[16..<24].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (-60...300).contains(date.timeIntervalSince1970 - Double(timestamp)) else { throw SyncError.invalidFrame }
        let number = bytes[24..<32].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard let configuration = Int(exactly: number) else { throw SyncError.invalidFrame }
        let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                             bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return try GameMonsterTrackRequest(id: id, configuration: configuration)
    }

    static func materialRequest(_ command: GameMaterialTrackRequest, pairing: Pairing, date: Date = .now) throws -> Data {
        let bytes = try command.encoded()
        var header = withUnsafeBytes(of: command.id.uuid) { Data($0) }
        header.append(withUnsafeBytes(of: UInt64(max(0, date.timeIntervalSince1970)).bigEndian) { Data($0) })
        header.append(withUnsafeBytes(of: UInt64(bytes.count + 28).bigEndian) { Data($0) })
        let frame = try seal(header, pairedWith: pairing, context: materialHeaderContext)
        return try frame + seal(bytes, pairedWith: pairing, context: materialBodyContext + frame)
    }

    static func requestedMaterial(_ frame: Data, pairing: Pairing, date: Date = .now) throws -> (id: UUID, length: Int)? {
        guard let header = try? open(frame, pairedWith: pairing, context: materialHeaderContext) else { return nil }
        guard header.count == 32 else { throw SyncError.invalidFrame }
        let timestamp = header[16..<24].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let length = header[24..<32].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard (-60...300).contains(date.timeIntervalSince1970 - Double(timestamp)),
              (29...UInt64(GameMaterialTrackRequest.maxBytes + 28)).contains(length) else { throw SyncError.invalidFrame }
        let id = UUID(uuid: (header[0], header[1], header[2], header[3], header[4], header[5], header[6], header[7],
                             header[8], header[9], header[10], header[11], header[12], header[13], header[14], header[15]))
        return (id, Int(length))
    }

    static func materialCommand(_ body: Data, header: Data, id: UUID, pairing: Pairing) throws -> GameMaterialTrackRequest {
        let bytes = try open(body, pairedWith: pairing, context: materialBodyContext + header)
        let command = try JSONDecoder().decode(GameMaterialTrackRequest.self, from: bytes)
        guard command.id == id, command.isValid else { throw SyncError.invalidFrame }
        return command
    }

    static func response(_ snapshot: Data?, request: Data, pairing: Pairing) throws -> Data {
        let sealed = try seal(snapshot ?? Data(), pairedWith: pairing, context: responseContext + request)
        guard sealed.count <= maxFrameSize else { throw SyncError.invalidFrame }
        var size = UInt32(sealed.count).bigEndian
        return withUnsafeBytes(of: &size) { Data($0) } + sealed
    }

    private static func seal(_ bytes: Data, pairedWith pairing: Pairing, context: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(bytes, using: pairing.key, authenticating: context).combined else {
            throw SyncError.invalidFrame
        }
        return combined
    }

    private static func open(_ bytes: Data, pairedWith pairing: Pairing, context: Data) throws -> Data {
        try AES.GCM.open(.init(combined: bytes), using: pairing.key, authenticating: context)
    }

    static func receive(_ count: Int, on connection: NWConnection,
                        completion: @escaping (Result<Data, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            if let error { completion(.failure(error)) }
            else if let data, data.count == count { completion(.success(data)) }
            else { completion(.failure(SyncError.incomplete)) }
        }
    }

    static func discover(_ pairing: Pairing) async throws -> NWEndpoint {
        let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: .tcp)
        let queue = DispatchQueue(label: "remnant-save.discovery")
        return try await withCheckedThrowingContinuation { (reply: CheckedContinuation<NWEndpoint, Error>) in
            let result = Once(reply)
            browser.browseResultsChangedHandler = { entries, _ in
                guard let source = entries.first(where: {
                    if case .service(let name, _, _, _) = $0.endpoint { return name == pairing.name }
                    return false
                }) else { return }
                result.finish(.success(source.endpoint))
                browser.cancel()
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 4) {
                result.finish(.failure(SyncError.unavailable))
                browser.cancel()
            }
        }
    }

    static func fetch(from endpoint: NWEndpoint, pairing: Pairing, version: Data?,
                      includesTracking: Bool = true) async throws -> Data? {
        let request = try request(version: version, pairing: pairing, includesTracking: includesTracking)
        return try await exchange(request, with: endpoint, pairing: pairing)
    }

    static func track(_ command: GameMonsterTrackRequest, on endpoint: NWEndpoint, pairing: Pairing) async throws {
        let request = try trackRequest(command, pairing: pairing)
        try await confirmTracking(request, on: endpoint, pairing: pairing)
    }

    static func track(_ command: GameMaterialTrackRequest, on endpoint: NWEndpoint, pairing: Pairing) async throws {
        let request = try materialRequest(command, pairing: pairing)
        try await confirmTracking(request, on: endpoint, pairing: pairing)
    }

    private static func confirmTracking(_ request: Data, on endpoint: NWEndpoint, pairing: Pairing) async throws {
        let reply: Data?
        do {
            reply = try await exchange(request, with: endpoint, pairing: pairing, maxSize: 29)
        } catch {
            throw SyncError.trackUnavailable
        }
        if reply == Data([2]) { throw GameMonsterTrackRequest.TrackError.queueFull }
        guard reply == Data([1]) else { throw SyncError.trackUnavailable }
    }

    private static func exchange(_ request: Data, with endpoint: NWEndpoint, pairing: Pairing,
                                 maxSize: Int = maxFrameSize) async throws -> Data? {
        let connection = NWConnection(to: endpoint, using: .tcp)
        let queue = DispatchQueue(label: "remnant-save.transfer")
        return try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Data?, Error>) in
            let result = Once(reply)
            func finish(_ value: Result<Data?, Error>) {
                result.finish(value)
                connection.cancel()
            }
            connection.start(queue: queue)
            connection.send(content: request, completion: .contentProcessed { error in
                if let error { finish(.failure(error)); return }
                receive(4, on: connection) { header in
                    do {
                        let size = try header.get().reduce(0) { ($0 << 8) | Int($1) }
                        guard (28...maxSize).contains(size) else { throw SyncError.invalidFrame }
                        receive(size, on: connection) { payload in
                            finish(Result {
                                let bytes = try open(payload.get(), pairedWith: pairing, context: responseContext + request)
                                return bytes.isEmpty ? nil : bytes
                            })
                        }
                    } catch { finish(.failure(error)) }
                }
            })
            queue.asyncAfter(deadline: .now() + 5) { finish(.failure(SyncError.unavailable)) }
        }
    }

    // Callbacks and their timeout run on the same serial queue.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private var reply: CheckedContinuation<Value, Error>?
        init(_ reply: CheckedContinuation<Value, Error>) { self.reply = reply }
        func finish(_ value: Result<Value, Error>) {
            let continuation = reply
            reply = nil
            continuation?.resume(with: value)
        }
    }
}

extension LANSaveTransport {
    private static let partyHeader = Data("Remnant party header 1".utf8)
    private static let partyBody = Data("Remnant party body 1".utf8)

    static func party(_ command: PartyWriteRequest, code: String, host: String) async throws -> PartyWriteReply {
        let pairing = try Pairing(code: code)
        let endpoint: NWEndpoint
        if !host.isEmpty { endpoint = directEndpoint(host: host) }
        else { endpoint = try await discover(pairing) }
        let body = try JSONEncoder().encode(command)
        var header = withUnsafeBytes(of: command.id.uuid) { Data($0) }
        header.append(withUnsafeBytes(of: UInt64(Date.now.timeIntervalSince1970).bigEndian) { Data($0) })
        header.append(withUnsafeBytes(of: UInt64(body.count + 28).bigEndian) { Data($0) })
        let frame = try seal(header, pairedWith: pairing, context: partyHeader)
        let packet = try frame + seal(body, pairedWith: pairing, context: partyBody + frame)
        guard let reply = try await exchange(packet, with: endpoint, pairing: pairing, maxSize: 8192) else { throw SyncError.incomplete }
        return try JSONDecoder().decode(PartyWriteReply.self, from: reply)
    }

    static func partyLength(_ frame: Data, pairing: Pairing) throws -> Int? {
        guard let bytes = try? open(frame, pairedWith: pairing, context: partyHeader) else { return nil }
        guard bytes.count == 32 else { throw SyncError.invalidFrame }
        let date = bytes[16..<24].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let length = bytes[24..<32].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        guard (-60...300).contains(Date.now.timeIntervalSince1970 - Double(date)), (29...8192).contains(length) else { throw SyncError.invalidFrame }
        return Int(length)
    }

    static func partyCommand(_ body: Data, header: Data, pairing: Pairing) throws -> PartyWriteRequest {
        let raw = try open(body, pairedWith: pairing, context: partyBody + header)
        let cmd = try JSONDecoder().decode(PartyWriteRequest.self, from: raw)
        let plain = try open(header, pairedWith: pairing, context: partyHeader)
        guard withUnsafeBytes(of: cmd.id.uuid, { Data($0) }) == plain.prefix(16) else { throw SyncError.invalidFrame }
        return cmd
    }
}
