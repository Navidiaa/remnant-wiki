import SwiftUI

struct EbookReference: Decodable {
    struct Opening: Decodable, Identifiable {
        let title, group, condition, reentry: String
        let mapIDs: [String]
        var id: String { title }
        var destination: String? { mapIDs.first }
    }

    struct DigBonus: Decodable, Identifiable {
        let region, location, mapName: String
        let mapIDs: [String]
        var id: String { region }
        var destination: String? { mapIDs.first }
    }

    struct Photo: Decodable, Identifiable {
        let id, title, path: String

        var image: UIImage? {
            guard let url = Bundle.main.resourceURL?
                .appending(path: "Walkthrough/Ebook/Images", directoryHint: .isDirectory)
                .appending(path: path) else { return nil }
            return UIImage(contentsOfFile: url.path)
        }
    }

    struct Formation: Decodable, Identifiable {
        struct Effect: Decodable {
            let label, value: String
        }
        struct Position: Decodable, Identifiable {
            let position: String
            let values: [Effect]
            var id: String { position }
        }

        let id, title, subtitle, group: String
        var entryID: String { "formation:" + id }
        let grid: [[String]]
        let stats: [Position]
        let requirements: [String]
        let effects: [Effect]
    }

    struct Arcana: Decodable {
        let id, title, participants, leader, members: String
        var entryID: String { "arcana:" + id }
    }

    struct BlueArt: Decodable {
        let id, title, category, target, leader: String
        let character, weapon, learning, engagement, other, attribute: String?
        let ap, globalMorale, unitMorale: Int?

        var entryID: String { "blue-art:" + id }
    }

    struct Character: Decodable {
        struct Section: Decodable, Identifiable {
            struct Field: Decodable {
                let label, value: String
            }

            let title: String
            let fields: [Field]
            var id: String { title }
        }

        let id, title, group: String
        let sections: [Section]
        var entryID: String { "guide:逐人培养:" + title }
    }

    let openings: [Opening]
    let digBonuses: [DigBonus]
    let formations: [Formation]
    let arcana: [Arcana]
    let blueArts: [BlueArt]
    let characters: [Character]
    let walkthroughImages: [String: [Photo]]

    static let bundled: Self? = {
        guard let url = Bundle.main.url(forResource: "reference", withExtension: "json",
                                        subdirectory: "Walkthrough/Ebook"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()
}

enum EbookPage: String, CaseIterable, Identifiable {
    case openings = "地图开放条件"
    case dig = "挖掘机器人加成"

    var id: Self { self }

    var icon: String {
        switch self {
        case .openings: "map"
        case .dig: "hammer"
        }
    }
}

struct EbookReferenceView: View {
    let page: EbookPage
    let close: () -> Void
    let openQuest: (String) -> Void
    let openMap: (String) -> Void
    @State private var query = ""

    var body: some View {
        NavigationStack {
            Group {
                if let book = EbookReference.bundled {
                    switch page {
                    case .openings: openingIndex(book.openings)
                    case .dig: digIndex(book.digBonuses)
                    }
                } else {
                    ContentUnavailableView("资料无法载入", systemImage: page.icon)
                }
            }
            .navigationTitle(page.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("返回首页", systemImage: "house", action: close) }
        }
        .questLinks(openQuest)
        .tint(Palette.blue)
    }

    private func openingIndex(_ openings: [EbookReference.Opening]) -> some View {
        let results = openings.filter { matches($0.title, $0.condition, $0.reentry) }
        return List {
            ForEach(["城镇", "野外与迷宫", "剧情与任务战场"], id: \.self) { group in
                let rows = results.filter { $0.group == group }
                if !rows.isEmpty {
                    Section(group) {
                        ForEach(rows) { row in
                            mapRow(destination: row.destination) { EbookOpeningRow(row: row) }
                        }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "搜索地点或任务")
        .overlay {
            if results.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private func digIndex(_ bonuses: [EbookReference.DigBonus]) -> some View {
        let results = bonuses.filter { matches($0.region, $0.mapName, $0.location) }
        return List {
            Section {
                ForEach(results) { row in
                    mapRow(destination: row.destination) { EbookDigBonusRow(row: row) }
                }
            } footer: {
                Text("每处可增加 1 次采集上限，并补满采集次数。")
            }
        }
        .searchable(text: $query, prompt: "搜索地区或子地图")
        .overlay {
            if results.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }

    private func mapRow<Row: View>(destination: String?, @ViewBuilder row: () -> Row) -> some View {
        HStack(alignment: .top, spacing: 12) {
            row()
                .frame(maxWidth: .infinity, alignment: .leading)
            if let destination {
                Button("打开地图", systemImage: "map") { openMap(destination) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
    }

    private func matches(_ values: String...) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || values.contains { $0.localizedStandardContains(term) }
    }
}

struct EbookOpeningRow: View {
    let row: EbookReference.Opening

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title).font(CodexType.title)
            if !row.condition.isEmpty { LabeledContent("开放条件") { Text(QuestReferences.text(row.condition)) } }
            if !row.reentry.isEmpty { LabeledContent("再次进入") { Text(QuestReferences.text(row.reentry)) } }
        }
        .font(CodexType.body)
    }
}

struct EbookDigBonusRow: View {
    let row: EbookReference.DigBonus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.region == row.mapName ? row.region : "\(row.region) · \(row.mapName)")
                .font(CodexType.title)
            Text(row.location).font(CodexType.body)
        }
    }
}

struct EbookPhotoList: View {
    let photos: [EbookReference.Photo]
    @State private var selected: EbookReference.Photo?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(photos) { photo in
                if let image = photo.image {
                    Button { selected = photo } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Image(uiImage: image).resizable().scaledToFit()
                                .accessibilityHidden(true)
                            Label(photo.title, systemImage: "arrow.up.left.and.arrow.down.right")
                                .font(CodexType.small)
                                .foregroundStyle(Palette.secondaryInk)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .sheet(item: $selected) { photo in
            NavigationStack {
                ScrollView {
                    if let image = photo.image {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel(photo.title)
                            .frame(maxWidth: .infinity)
                            .padding(12)
                    }
                }
                .background(Palette.paper)
                .navigationTitle(photo.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("关闭") { selected = nil } }
            }
        }
    }
}
