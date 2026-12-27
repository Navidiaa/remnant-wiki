import Foundation

enum PartyBridge {
    static func handle(_ command: PartyWriteRequest, folder: URL) throws -> Data {
        let support = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let configURL = support.appendingPathComponent("party-runtime.json")
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return try JSONEncoder().encode(PartyWriteReply(slot: nil, message: "Mac 未启用编队回写。可以保存预设，原存档不会被修改。"))
        }
        let config = try Data(contentsOf: configURL)
        struct Runtime: Decodable { let python, game: String }
        let runtime = try JSONDecoder().decode(Runtime.self, from: config)
        let worker = Process(), input = Pipe(), output = Pipe()
        worker.executableURL = URL(fileURLWithPath: runtime.python)
        worker.arguments = [support.appendingPathComponent("party_save.py").path, folder.path,
                            support.appendingPathComponent("party-formations.json").path, runtime.game]
        worker.standardInput = input; worker.standardOutput = output
        try worker.run()
        try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(command))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        worker.waitUntilExit()
        guard worker.terminationStatus == 0, (try? JSONDecoder().decode(PartyWriteReply.self, from: data)) != nil else {
            return try JSONEncoder().encode(PartyWriteReply(slot: nil, message: "Mac 编队计算服务未就绪，请更新存档桥。"))
        }
        return data
    }
}
