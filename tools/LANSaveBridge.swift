import Darwin
import Foundation
import Network

private final class SaveSnapshot {
    private struct File: Equatable {
        let name: String
        let slot: Int
        let modified: Date
        let inode: UInt64
        let size: Int
    }

    private let folder: URL
    private let trackingFile: URL
    private let battleFile: URL
    private let acquisitionFile: URL
    private var previous: [File]?
    private var cached = Data()
    private var version = Data()
    private var lastTracking: Data?
    private var lastBattle: Data?
    private var lastAcquisition: Data?
    private var trackedSaveVersion: Data?
    private var payloadWithTracking = Data()
    private var versionWithTracking = Data()

    init(folder: URL) {
        self.folder = folder
        let root = folder.deletingLastPathComponent()
        trackingFile = root.appendingPathComponent("素材追踪/tracking.json")
        battleFile = root.appendingPathComponent(GameBattleSnapshot.fileName)
        acquisitionFile = root.appendingPathComponent(GameItemAcquisition.fileName)
    }

    private func files() throws -> [File] {
        let manager = FileManager.default
        return try manager.contentsOfDirectory(atPath: folder.path).sorted().compactMap { name in
            guard let slot = LANSaveTransport.SaveFile.slot(named: name) else { return nil }
            let attributes = try manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let modified = attributes[.modificationDate] as? Date,
                  let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                  let size = (attributes[.size] as? NSNumber)?.intValue,
                  (1...LANSaveTransport.maxSaveSize).contains(size) else { return nil }
            return File(name: name, slot: slot, modified: modified, inode: inode, size: size)
        }
    }

    func newerThan(_ known: Data, includesTracking: Bool) throws -> Data? {
        let before = try files()
        if before != previous {
            let saved = try before.map { file in
                let data = try Data(contentsOf: folder.appendingPathComponent(file.name))
                guard data.count == file.size else { throw LANSaveTransport.SyncError.incomplete }
                return LANSaveTransport.SaveFile(slot: file.slot, modified: file.modified, data: data)
            }
            // The game swaps the committed directory. Retry if a commit changed it during this read.
            guard before == (try files()) else { throw LANSaveTransport.SyncError.incomplete }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            cached = try encoder.encode(saved)
            version = LANSaveTransport.version(of: cached)
            previous = before
        }
        guard includesTracking else { return known == version ? nil : cached }
        // The game atomically replaces this export, independently of the committed save.
        let size = try? trackingFile.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let tracking = size.map { (1...LANSaveTransport.maxSaveSize).contains($0) } == true
            ? try? Data(contentsOf: trackingFile) : nil
        let battle = GameLiveExports.readData(at: battleFile).flatMap {
            GameBattleSnapshot.decode($0)?.isRecent == true ? $0 : nil
        }
        let acquisition = GameLiveExports.readData(at: acquisitionFile).flatMap {
            GameItemAcquisition.decode($0) != nil ? $0 : nil
        }
        if trackedSaveVersion != version || lastTracking != tracking || lastBattle != battle || lastAcquisition != acquisition {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            payloadWithTracking = try encoder.encode(
                LANSaveTransport.Snapshot(saves: cached, tracking: tracking, battle: battle, acquisition: acquisition))
            versionWithTracking = LANSaveTransport.version(of: payloadWithTracking)
            trackedSaveVersion = version
            lastTracking = tracking
            lastBattle = battle
            lastAcquisition = acquisition
        }
        return known == versionWithTracking ? nil : payloadWithTracking
    }
}

@main
private enum LANSaveBridge {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            fputs("Usage: remnant-save-bridge COMMITTED_SAVE_DIRECTORY PAIRING_CODE_FILE\n", stderr)
            exit(64)
        }
        let pairing = try LANSaveTransport.Pairing(code: String(contentsOfFile: arguments[2], encoding: .utf8))
        let savedGames = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let snapshot = SaveSnapshot(folder: savedGames)
        let queue = DispatchQueue(label: "remnant-save.bridge")
        let parameters = NWParameters.tcp
        parameters.acceptLocalOnly = true
        let listener = try NWListener(using: parameters, on: LANSaveTransport.directPort)
        listener.service = NWListener.Service(name: pairing.name, type: LANSaveTransport.serviceType, domain: "local.")
        listener.stateUpdateHandler = { state in
            if case .failed(let error) = state {
                fputs("LAN save service failed: \(error)\n", stderr)
                exit(1)
            }
        }
        var active = 0
        listener.newConnectionHandler = { connection in
            guard active < 16 else { connection.cancel(); return }
            active += 1
            connection.stateUpdateHandler = { state in
                if case .cancelled = state {
                    active -= 1
                    connection.stateUpdateHandler = nil
                } else if case .failed = state {
                    connection.cancel()
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
            func respond(_ data: Data?, to frame: Data) throws {
                let response = try LANSaveTransport.response(data, request: frame, pairing: pairing)
                connection.send(content: response, isComplete: true, completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
            LANSaveTransport.receive(LANSaveTransport.requestSize, on: connection) { request in
                do {
                    let frame = try request.get()
                    if let length = try LANSaveTransport.partyLength(frame, pairing: pairing) {
                        LANSaveTransport.receive(length, on: connection) { payload in
                            do {
                                let body = try payload.get()
                                let cmd = try LANSaveTransport.partyCommand(body, header: frame, pairing: pairing)
                                let reply = try PartyBridge.handle(cmd, folder: savedGames)
                                try respond(reply, to: frame + body)
                            } catch { connection.cancel() }
                        }
                        return
                    }
                    if let batch = try LANSaveTransport.requestedMaterial(frame, pairing: pairing) {
                        LANSaveTransport.receive(batch.length, on: connection) { payload in
                            do {
                                let body = try payload.get()
                                let command = try LANSaveTransport.materialCommand(body, header: frame, id: batch.id, pairing: pairing)
                                let reply: UInt8
                                do {
                                    try command.enqueue(in: savedGames.deletingLastPathComponent())
                                    reply = 1
                                } catch GameMonsterTrackRequest.TrackError.queueFull {
                                    reply = 2
                                }
                                try respond(Data([reply]), to: frame + body)
                            } catch { connection.cancel() }
                        }
                        return
                    }
                    let data: Data?
                    if let command = try LANSaveTransport.requestedMonster(frame, pairing: pairing) {
                        do {
                            try command.enqueue(in: savedGames.deletingLastPathComponent())
                            data = Data([1])
                        } catch GameMonsterTrackRequest.TrackError.queueFull {
                            data = Data([2])
                        }
                    } else {
                        let request = try LANSaveTransport.requestedVersion(frame, pairing: pairing)
                        data = try snapshot.newerThan(request.version, includesTracking: request.includesTracking)
                    }
                    try respond(data, to: frame)
                } catch {
                    connection.cancel()
                }
            }
        }
        listener.start(queue: queue)
        withExtendedLifetime(listener) { dispatchMain() }
    }
}
