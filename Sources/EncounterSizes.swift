import Foundation

struct EncounterSizes: Decodable {
    private let points: [String: [Int]]
    // Each band stores minimum BR, total members, then the distinct config IDs.
    private let encounters: [String: [[Int]]]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "encounter-sizes", withExtension: "json",
                                       subdirectory: "Walkthrough"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func label(resource: String, point: String, battleRank: Int?, configurations: Set<Int>) -> String? {
        let values = totals(resource: resource, point: point, battleRank: battleRank, configurations: configurations)
        guard let minimum = values.min(), let maximum = values.max() else { return nil }
        return minimum == maximum ? "×\(minimum)" : "×\(minimum)–\(maximum)"
    }

    func minimumCount(resource: String, point: String, battleRank: Int?, configuration: Int) -> Int? {
        totals(resource: resource, point: point, battleRank: battleRank, configurations: [configuration]).min()
    }

    private func totals(resource: String, point: String, battleRank: Int?, configurations: Set<Int>) -> [Int] {
        let key = resource.uppercased() + "/" + point
        guard let ids = points[key] else { return [] }
        return ids.flatMap { id -> [Int] in
            let all = encounters[String(id), default: []].filter { $0.count >= 2 }
            let active = battleRank.map { br in Array(all.filter { $0[0] <= br }.suffix(1)) } ?? all
            return active.compactMap { band in
                let members = band[1]
                guard members > 0, configurations.isEmpty || !configurations.isDisjoint(with: band.dropFirst(2)) else {
                    return nil
                }
                return members
            }
        }
    }
}
