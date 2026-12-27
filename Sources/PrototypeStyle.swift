import SwiftUI
import ImageIO

@MainActor
enum WikiHaptics {
    private static let generator = UISelectionFeedbackGenerator()

    static func selection() {
        generator.selectionChanged()
    }
}

enum CodexType {
    static let display = Font.custom("STSongti-SC-Bold", size: 34, relativeTo: .largeTitle)
    static let title = Font.custom("PingFangSC-Semibold", size: 16, relativeTo: .headline)
    static let body = Font.custom("PingFangSC-Regular", size: 14, relativeTo: .body)
    static let small = Font.custom("PingFangSC-Regular", size: 13, relativeTo: .subheadline)
    static let label = Font.custom("PingFangSC-Semibold", size: 11, relativeTo: .caption2)
    static let number = Font.custom("Menlo-Regular", size: 13, relativeTo: .footnote)
}

struct WikiTrailingToolbarItem<Content: View>: ToolbarContent {
    var pinned = false
    @ViewBuilder let content: () -> Content

    private var placement: ToolbarItemPlacement {
        if #available(iOS 27.0, *), pinned { return .topBarPinnedTrailing }
        return .topBarTrailing
    }

    var body: some ToolbarContent {
        if #available(iOS 27.1, *) {
            ToolbarItem(placement: placement, content: content)
                .axisBehavior(.verticalPreferred)
        } else {
            ToolbarItem(placement: placement, content: content)
        }
    }
}

extension EnvironmentValues {
    @Entry var wikiDuoClosed: Bool? = nil
}

struct WikiDuoScreenContext: ViewModifier {
    @State private var closed: Bool?

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.environment(\.wikiDuoClosed, closed)
                .onHingeChange { _, context in
                    closed = context.hinge.map { $0.status == .closed }
                }
        } else {
            content
        }
    }
}

extension View {
    func wikiOuterDetailNavigation<ID: Equatable>(_ current: ID?, in ordered: [ID],
                                                   select: @escaping (ID) -> Void) -> some View {
        modifier(WikiOuterDetailNavigation(current: current, ordered: ordered, select: select))
    }
}

private struct WikiOuterDetailNavigation<ID: Equatable>: ViewModifier {
    let current: ID?
    let ordered: [ID]
    let select: (ID) -> Void
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            if #available(iOS 27.1, *), environment.toolbarVerticalEdge != nil,
               environment.wikiDuoClosed ?? (environment.horizontalSizeClass == .compact),
               let current, let index = ordered.firstIndex(of: current), ordered.count > 1 {
                VStack(spacing: 0) {
                    Divider()
                    HStack(spacing: 12) {
                        Button {
                            select(ordered[index - 1])
                        } label: {
                            Label("上一项", systemImage: "chevron.backward")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .disabled(index == 0)
                        .accessibilityIdentifier("wiki-detail-previous")
                        Button {
                            select(ordered[index + 1])
                        } label: {
                            Label("下一项", systemImage: "chevron.forward")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .disabled(index == ordered.count - 1)
                        .accessibilityIdentifier("wiki-detail-next")
                    }
                    .font(CodexType.body)
                    .buttonStyle(.bordered)
                    .padding(.horizontal, WikiPaneStyle.detailInset)
                    .padding(.vertical, 8)
                }
                .background(Palette.paper)
            }
        }
    }
}

enum WikiPaneStyle {
    static let sidebarInset: CGFloat = 8
    static let sidebarSpacing: CGFloat = 5
    static let detailInset: CGFloat = 16
    static let detailSpacing: CGFloat = 16
    static let foldSpacing: CGFloat = 8
}

extension View {
    func wikiSidebarCard(selected: Bool = false, fill: Color = Palette.card) -> some View {
        background(fill, in: .rect(cornerRadius: 8))
            .codexOutline(selected: selected)
    }

    func wikiSidebarRow(selected: Bool = false) -> some View {
        frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(6)
            .wikiSidebarCard(selected: selected)
            .contentShape(Rectangle())
    }

    func wikiDetailCard() -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card, in: .rect(cornerRadius: 12))
            .codexOutline(radius: 12)
    }

    func codexOutline(radius: CGFloat = 8, selected: Bool = false) -> some View {
        overlay(RoundedRectangle(cornerRadius: radius)
            .strokeBorder(selected ? Palette.blue : Palette.outline, lineWidth: selected ? 1.5 : 1))
    }

    func codexChip(active: Bool = false) -> some View {
        font(CodexType.label)
            .foregroundStyle(active ? Palette.onBlue : Palette.secondaryInk)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(active ? Palette.blue : Palette.card, in: .capsule)
            .overlay(Capsule().strokeBorder(active ? Color.clear : Palette.outline))
            .frame(minHeight: 38)
            .contentShape(Rectangle())
    }
}

struct CodexBadge: View {
    let title: String
    var tone: Tone = .plain
    var symbol: String? = nil
    var iconOnly = false
    enum Tone { case plain, gold, green, teal, blue, purple, red }

    var body: some View {
        let colors: (Color, Color) = switch tone {
        case .plain: (Palette.secondaryInk, Palette.sidebar)
        case .gold: (Palette.gold, Palette.goldWash)
        case .green: (Palette.green, Palette.greenWash)
        case .teal: (Palette.teal, Palette.tealWash)
        case .blue: (Palette.blue, Palette.selection)
        case .purple: (Palette.weaponArt, Palette.purpleWash)
        case .red: (Palette.red, Palette.redWash)
        }
        Group {
            if iconOnly, let symbol {
                Image(systemName: symbol)
                    .fixedSize()
                    .accessibilityLabel(title)
            } else {
                HStack(spacing: 4) {
                    if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                    Text(title)
                }
            }
        }
            .font(CodexType.label).foregroundStyle(colors.0)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(colors.1, in: .capsule)
    }
}

struct WeaponArtDirectionBadges: View {
    let direction: Entry.WeaponArtDirection

    var body: some View {
        HStack(spacing: 3) {
            if direction != .speed {
                CodexBadge(title: "力", tone: .red).accessibilityLabel("力量型武技派生")
            }
            if direction != .power {
                CodexBadge(title: "速", tone: .blue).accessibilityLabel("速度型武技派生")
            }
        }
        .fixedSize()
    }
}

struct MaterialLimitBadge: View {
    let item: String?
    var showsCount = false

    var body: some View {
        if let item, let maximum = Catalog.materialPlaythroughLimits[item] {
            let scarce = maximum <= 2
            CodexBadge(title: "单周目最多 \(maximum) 个",
                       tone: scarce ? .purple : .gold,
                       symbol: "diamond",
                       iconOnly: !showsCount)
                .fixedSize(horizontal: !showsCount, vertical: false)
        }
    }
}

struct EquipmentLimitBadge: View {
    let id: String

    var body: some View {
        if let maximum = Catalog.equipmentLimit(id) {
            CodexBadge(title: "单周目最多 \(maximum) 件", tone: .purple, symbol: "diamond", iconOnly: true)
                .fixedSize()
        }
    }
}

struct OwnedAccessoryBadge: View {
    let id: String
    @Environment(\.materialSaveProgress) private var progress

    var body: some View {
        let gameID = Catalog.accessoryGameID(id) ?? id
        if let item = UInt32(gameID.dropFirst("item:".count)), progress?.ownedAccessories.contains(item) == true {
            CodexBadge(title: "已拥有", tone: .green, symbol: "checkmark", iconOnly: true)
                .fixedSize()
        }
    }
}

struct MonsterMarkBadges: View {
    let marks: MonsterMarks

    var body: some View {
        if marks.contains(.onceOnly) {
            CodexBadge(title: "只刷新一次的稀有怪", tone: .gold, symbol: "exclamationmark", iconOnly: true)
        }
        if marks.contains(.purpleDrop) {
            CodexBadge(title: "可产出单周目最多 1–2 个的素材", tone: .purple, symbol: "diamond", iconOnly: true)
        }
        if marks.contains(.goldDrop) {
            CodexBadge(title: "可产出单周目最多 3–5 个的素材", tone: .gold, symbol: "diamond", iconOnly: true)
        }
    }
}

struct CodexMetric: View {
    let title: String
    let value: String
    var accent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            Text(value).font(CodexType.number).monospacedDigit()
                .foregroundStyle(accent ? Palette.teal : Palette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Palette.card, in: .rect(cornerRadius: 8))
        .codexOutline()
    }
}

struct MonsterPortrait: View {
    let config: String
    var size: CGFloat = 96

    var body: some View {
        CatalogThumbnail(image: PortraitLibrary.monsters.image(for: config), symbol: "pawprint", size: size)
            .accessibilityIdentifier("monster-portrait-" + config)
    }
}

struct WeaponThumbnail: View {
    let entryID: String
    let size: CGFloat
    var fallbackSymbol = "hammer"

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: (Request, UIImage)?

    private struct Request: Hashable {
        let id: String
        let pixels: Int
    }

    var body: some View {
        let request = Request(id: entryID, pixels: max(1, Int(ceil(size * displayScale))))
        CatalogThumbnail(image: loaded?.0 == request ? loaded?.1 : nil, symbol: fallbackSymbol, size: size)
            .task(id: request) {
                guard loaded?.0 != request,
                      let image = await WeaponThumbnailImages.shared.image(for: request.id, pixels: request.pixels),
                      !Task.isCancelled else { return }
                loaded = (request, image)
            }
    }
}

private actor WeaponThumbnailImages {
    static let shared = WeaponThumbnailImages()
    private let filenames = PortraitLibrary.filenameIndex("index", subdirectory: "WeaponThumbnails")
    private let cache = NSCache<NSString, UIImage>()

    init() { cache.totalCostLimit = 24 * 1024 * 1024 }

    func image(for id: String, pixels: Int) -> UIImage? {
        guard !Task.isCancelled, let file = filenames[id] else { return nil }
        let key = "\(file)/\(pixels)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard let url = Bundle.main.url(forResource: file, withExtension: "png", subdirectory: "WeaponThumbnails"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: thumbnail)
        cache.setObject(image, forKey: key, cost: thumbnail.bytesPerRow * thumbnail.height)
        return image
    }
}

struct CharacterPortrait: View {
    let entryID: String
    var size: CGFloat = 96
    var teammateID: Int? = nil

    static func guideID(named name: String) -> String {
        let aliases = ["伊莉娜": "依莉娜", "佐利安": "佐丽安", "戈尔公爵": "戈尔公"]
        return "guide:逐人培养:" + (aliases[name] ?? name)
    }

    var body: some View {
        let image = PortraitLibrary.characters.image(for: entryID)
            ?? teammateID.flatMap { PortraitLibrary.monsters.image(for: "character:\($0)") }
        CatalogThumbnail(image: image, symbol: "person", size: size)
    }
}

private struct CatalogThumbnail: View {
    let image: UIImage?
    let symbol: String
    let size: CGFloat

    var body: some View {
        let radius: CGFloat = size >= 64 ? 12 : 6
        Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: symbol).font(.system(size: size * 0.32)).foregroundStyle(Palette.blue)
            }
        }
        .frame(width: size, height: size)
        .background(Palette.sidebar, in: .rect(cornerRadius: radius))
        .clipShape(.rect(cornerRadius: radius))
        .codexOutline(radius: radius)
        .accessibilityHidden(true)
    }
}

private final class PortraitLibrary {
    static let monsters = PortraitLibrary(directory: "Portraits", filenames: Dictionary(
        uniqueKeysWithValues: book.query("select config,file from model").map { row in
            (row[0], (row[1] as NSString).deletingPathExtension)
        }).merging(filenameIndex("teammate-portraits", subdirectory: "Walkthrough")) { current, _ in current })
    static let characters = PortraitLibrary(directory: "Walkthrough/Ebook/Characters", filenames: Dictionary(
        uniqueKeysWithValues: (EbookReference.bundled?.characters ?? []).map { ($0.entryID, $0.id) }
    ))

    private let directory: String
    private let filenames: [String: String]
    private let images = NSCache<NSString, UIImage>()

    private init(directory: String, filenames: [String: String]) {
        self.directory = directory
        self.filenames = filenames
        images.totalCostLimit = 24 * 1024 * 1024
    }

    static func filenameIndex(_ name: String, subdirectory: String) -> [String: String] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: subdirectory),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    func image(for entryID: String) -> UIImage? {
        guard let filename = filenames[entryID] else { return nil }
        let key = filename as NSString
        if let image = images.object(forKey: key) { return image }
        guard let url = Bundle.main.url(forResource: filename, withExtension: "png", subdirectory: directory),
              let image = UIImage(contentsOfFile: url.path) else { return nil }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(image, forKey: key, cost: cost)
        return image
    }
}

struct CodexTableRow {
    let title: String
    var note = ""
    let tag: String
    let number: String
    let route: Route?
    var marker: String = ""
    var progressDrop: MaterialProgressRules.Drop? = nil
}

struct CodexTable: View {
    let columns: [String]
    let rows: [[String]]
    let makeRow: ([String]) -> CodexTableRow
    let open: (Route) -> Void
    var selectMarker: ((String) -> Void)? = nil
    var eagerRows = false
    @State private var limit = 18
    @State private var fitsColumns = false
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption2) private var methodWidth: CGFloat = 104
    @ScaledMetric(relativeTo: .footnote) private var chanceWidth: CGFloat = 73
    private let markerWidth: CGFloat = 36

    var body: some View {
        let markerSpace = selectMarker == nil ? 0 : markerWidth + 4
        let minimumWidth = 112 + methodWidth + chanceWidth + 32 + markerSpace
        table(wide: fitsColumns && !textSize.isAccessibilitySize)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.width >= minimumWidth } action: { fitsColumns = $0 }
    }

    private func table(wide: Bool) -> some View {
        Group {
            if eagerRows {
                VStack(alignment: .leading, spacing: 0) { tableRows(wide: wide) }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) { tableRows(wide: wide) }
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 10))
        .clipShape(.rect(cornerRadius: 10)).codexOutline(radius: 10)
    }

    @ViewBuilder private func tableRows(wide: Bool) -> some View {
        if wide {
            HStack(spacing: 4) {
                HStack(spacing: 8) {
                    Text(columns[0]).frame(maxWidth: .infinity, alignment: .leading)
                    Text(columns[1]).frame(width: methodWidth, alignment: .leading)
                    Text(columns[2]).frame(width: chanceWidth, alignment: .trailing)
                }.padding(.horizontal, 8)
                if selectMarker != nil { Color.clear.frame(width: markerWidth, height: 1) }
            }
            .font(CodexType.label).foregroundStyle(Palette.secondaryInk)
            .padding(.vertical, 7)
            .background(Palette.sidebar)
            .accessibilityHidden(true)
        }
        ForEach(rows.indices.prefix(limit), id: \.self) { index in
            let row = makeRow(rows[index])
            VStack(alignment: .leading, spacing: 0) {
                if wide || index > 0 { Rectangle().fill(Palette.outline).frame(height: 1) }
                HStack(spacing: 4) {
                    if let route = row.route {
                        Button { open(route) } label: {
                            cells(row, wide: wide)
                        }.buttonStyle(.plain).accessibilityIdentifier("link-" + route.id)
                    } else {
                        cells(row, wide: wide)
                    }
                    if let selectMarker {
                        if !row.marker.isEmpty {
                            Button { selectMarker(row.marker) } label: {
                                Image(systemName: "mappin.circle").frame(width: markerWidth, height: 44)
                            }.buttonStyle(.plain).foregroundStyle(Palette.blue)
                                .accessibilityLabel("定位 " + row.title)
                        } else if wide {
                            Color.clear.frame(width: markerWidth, height: 1).accessibilityHidden(true)
                        }
                    }
                }
            }
        }
        if rows.count > limit {
            Rectangle().fill(Palette.outline).frame(height: 1)
            MoreRowsButton(count: rows.count, limit: $limit)
                .buttonStyle(.plain).foregroundStyle(Palette.blue).font(CodexType.body)
                .padding(.horizontal, 8)
        }
    }

    @ViewBuilder private func cells(_ row: CodexTableRow, wide: Bool) -> some View {
        if wide {
            HStack(alignment: .top, spacing: 8) {
                item(row).frame(maxWidth: .infinity, alignment: .leading)
                CodexBadge(title: row.tag, tone: tone(row.tag)).frame(width: methodWidth, alignment: .leading)
                likelihood(row).frame(width: chanceWidth, alignment: .trailing)
            }.cellSpacing()
        } else {
            VStack(alignment: .leading, spacing: 5) {
                item(row)
                HStack {
                    CodexBadge(title: row.tag, tone: tone(row.tag))
                    Spacer(minLength: 4)
                    likelihood(row)
                }
            }.cellSpacing()
        }
    }

    private func item(_ row: CodexTableRow) -> some View {
        HStack(alignment: .top, spacing: 6) {
            if let route = row.route, route.id.hasPrefix("monster:") {
                MonsterPortrait(config: route.id, size: 32)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    ReferenceItemTitle(title: row.title, id: row.route?.id, fallback: row.route == nil ? Palette.ink : Palette.blue)
                        .font(CodexType.body.weight(.semibold))
                    MaterialLimitBadge(item: row.route?.id)
                    if let drop = row.progressDrop { MaterialProgressBadge(drop: drop) }
                }
                if !row.note.isEmpty { Text(row.note).font(CodexType.small).foregroundStyle(Palette.secondaryInk) }
            }
        }
    }

    private func likelihood(_ row: CodexTableRow) -> some View {
        Text(row.number.isEmpty ? "-" : row.number)
            .foregroundStyle(row.number.isEmpty ? Palette.secondaryInk : Palette.ink)
            .font(CodexType.number)
            .multilineTextAlignment(.trailing)
    }

    private func tone(_ method: String) -> CodexBadge.Tone {
        if method.contains("稀有") || method.contains("必掉") { return .gold }
        if method.contains("分解") || method.contains("捕获") || method.contains("采") || method.contains("挖") { return .teal }
        return .plain
    }
}

private extension View {
    func cellSpacing() -> some View {
        padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
    }
}

extension View {
    func questLinks(_ open: @escaping (String) -> Void) -> some View {
        environment(\.openURL, OpenURLAction { url in
            guard let id = QuestReferences.id(for: url) else { return .discarded }
            open(id)
            return .handled
        })
    }
}
