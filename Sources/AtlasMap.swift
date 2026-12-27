import ImageIO
import SwiftUI

enum RegionGuideMaps {
    static let sourceNames = [
        "罗蓓莉亚废墟": "罗蓓利亚废墟",
        "龙宫": "龙城樱宫",
        "圣地": "圣域",
        "大砂海": "大沙海",
        "灵峰瓦格尔": "灵峰瓦格尔山",
    ]

    struct Page: Decodable, Identifiable {
        let file: String
        let title: String
        let source: URL

        var id: String { file }

        var image: UIImage? {
            guard let url = Bundle.main.url(forResource: file, withExtension: nil,
                                            subdirectory: "RegionGuideMaps") else { return nil }
            return UIImage(contentsOfFile: url.path)
        }
    }

    static let pages: [String: [Page]] = {
        guard let url = Bundle.main.url(forResource: "index", withExtension: "json",
                                        subdirectory: "RegionGuideMaps"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: [Page]].self, from: data)) ?? [:]
    }()
}

struct RegionGuideGallery: View {
    let region: String
    let pages: [RegionGuideMaps.Page]
    @SceneStorage private var selectedID: String
    @State private var expanded: RegionGuideMaps.Page?

    init(region: String, pages: [RegionGuideMaps.Page]) {
        self.region = region
        self.pages = pages
        _selectedID = SceneStorage(wrappedValue: "", "wiki.regionGuidePage." + region)
    }

    var body: some View {
        if let selected = pages.first(where: { $0.id == selectedID }) ?? pages.first {
            VStack(alignment: .leading, spacing: 8) {
                if pages.count > 1 {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(pages) { page in
                                Button(page.title) { selectedID = page.id }
                                    .buttonStyle(.plain)
                                    .codexChip(active: selected.id == page.id)
                                    .accessibilityAddTraits(selected.id == page.id ? .isSelected : [])
                                    .accessibilityIdentifier("region-guide-page-" + page.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                }
                if let image = selected.image {
                    Button { expanded = selected } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 390)
                            .background(.white, in: .rect(cornerRadius: 8))
                            .clipShape(.rect(cornerRadius: 8))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .padding(9)
                                    .background(.regularMaterial, in: .circle)
                                    .padding(7)
                                    .accessibilityHidden(true)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("放大\(region) · \(selected.title)")
                    .accessibilityIdentifier("region-guide-preview")
                }
                Link("原图来源 · 爱生活", destination: selected.source)
                    .font(CodexType.small)
                    .frame(minHeight: 44)
                    .environment(\.openURL, OpenURLAction { _ in .systemAction })
            }
            .fullScreenCover(item: $expanded) { page in
                if let image = page.image {
                    RegionGuideViewer(page: page, image: image)
                }
            }
        }
    }
}

private struct RegionGuideViewer: View {
    let page: RegionGuideMaps.Page
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale = 1.0
    @State private var pan = CGSize.zero

    var body: some View {
        NavigationStack {
            MapSurface(raster: image, imageSize: image.size, points: [], framingPoints: [],
                       highlighted: [], highlightPulse: nil, selected: .constant(""),
                       scale: $scale, pan: $pan, showsPointPicker: false,
                       overviewTitle: page.title)
                .accessibilityIdentifier("region-guide-fullscreen")
                .clipped()
                .background(Palette.paper)
                .navigationTitle(page.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { dismiss() }
                            .accessibilityIdentifier("region-guide-close")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button("缩小", systemImage: "minus.magnifyingglass") { scale = max(1, scale / 1.5) }
                        Button("放大", systemImage: "plus.magnifyingglass") { scale = min(8, scale * 1.5) }
                    }
                }
        }
    }
}

struct MapPin: Identifiable {
    enum Kind: String, CaseIterable {
        case dig, rare, enemy, chest

        var title: String {
            switch self {
            case .dig: "采集"
            case .rare: "稀有怪 / 首领"
            case .enemy: "其他敌人"
            case .chest: "宝箱"
            }
        }

        var icon: String {
            switch self {
            case .dig: "leaf.fill"
            case .rare: "diamond.fill"
            case .enemy: "circle"
            case .chest: "square.fill"
            }
        }

        var legendColor: Color {
            switch self {
            case .dig: Palette.teal
            case .rare: Palette.gold
            case .enemy: Palette.secondaryInk
            case .chest: Palette.adaptive(0x91491D, 0xFFB484)
            }
        }
    }

    static let chestColor = Color(red: 0.99, green: 0.66, blue: 0.40)
    let id: String
    let kind: Kind
    let number, label, resource: String
    let u, v: CGFloat
    let onceOnlyRare: Bool

    var color: Color {
        switch kind {
        case .dig: Color(red: 0.36, green: 0.88, blue: 0.78)
        case .chest: Self.chestColor
        case .rare: Color(red: 1, green: 0.73, blue: 0.29)
        case .enemy: Color(red: 0.97, green: 0.90, blue: 0.70)
        }
    }
}

struct AtlasMap: View {
    let code: String
    var filter: Set<String>? = nil
    var highlighted: Set<String> = []
    var highlightPulse: Date?
    var heightLimit: CGFloat? = nil
    var allowsFiltering = false
    var showsPointPicker = true
    let encounterConfigurations: [String: Set<Int>]?
    @Environment(\.materialSaveProgress) private var materialSaveProgress
    @Binding var selection: String
    @AppStorage private var savedKinds: String
    @State private var scale = 1.0
    @State private var pan = CGSize.zero
    @State private var choosingPoint = false
    @State private var loaded: (file: URL, image: UIImage)?

    init(code: String, filter: Set<String>? = nil, highlighted: Set<String> = [], highlightPulse: Date? = nil,
         heightLimit: CGFloat? = nil, allowsFiltering: Bool = false, showsPointPicker: Bool = true,
         encounterConfigurations: [String: Set<Int>]? = nil, selection: Binding<String>) {
        self.code = WikiMapIndex.shared.canonical(code)
        self.filter = filter
        self.highlighted = highlighted
        self.highlightPulse = highlightPulse
        self.heightLimit = heightLimit
        self.showsPointPicker = showsPointPicker
        self.allowsFiltering = allowsFiltering
        self.encounterConfigurations = encounterConfigurations
        _selection = selection
        let saved = WikiMapIndex.shared.codes(for: code).lazy
            .compactMap { UserDefaults.standard.string(forKey: "wiki.mapVisibleKinds.\($0)") }.first
        _savedKinds = AppStorage(wrappedValue: saved ?? MapPin.Kind.chest.rawValue, "wiki.mapVisibleKinds.\(self.code)")
    }

    var body: some View {
        if let sheet = AtlasSheet.cached(code: code) {
            let scoped = filter.map { markers in sheet.points.filter { markers.contains($0.id) } } ?? sheet.points
            let visibleKinds = Set(savedKinds.split(separator: ",").compactMap { MapPin.Kind(rawValue: String($0)) })
            let points = allowsFiltering ? scoped.filter {
                visibleKinds.contains($0.kind) || highlighted.contains($0.id)
            } : scoped
            let counts = encounterLabels(points)
            VStack(alignment: .leading, spacing: 8) {
                if sheet.file == nil {
                    Label("点位示意图 · 仅显示相对位置，不表示通行路线", systemImage: "square.grid.3x3")
                        .font(.caption).foregroundStyle(.secondary)
                }
                MapSurface(raster: loaded?.file == sheet.file ? loaded?.image : nil, imageSize: sheet.size,
                           points: points, framingPoints: scoped, highlighted: highlighted, highlightPulse: highlightPulse,
                           selected: $selection, scale: $scale, pan: $pan, showsPointPicker: showsPointPicker,
                           encounterLabels: counts)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .frame(maxHeight: heightLimit)
                    .clipShape(.rect(cornerRadius: 8))
                    .codexOutline()
                if allowsFiltering {
                    filterLegend(visibleKinds)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { legend(hasChests: points.contains { $0.kind == .chest }) }
                        VStack(alignment: .leading) { legend(hasChests: points.contains { $0.kind == .chest }) }
                    }.font(.caption)
                }
                controls(hasPoints: showsPointPicker && !points.isEmpty)
                    .sheet(isPresented: $choosingPoint) {
                        CatalogOptionPicker(title: "选点", options: points, label: {
                            combined("点位 " + $0.number, $0.label, counts[$0.id] ?? "", $0.onceOnlyRare ? "！仅刷新一次" : "")
                        }) {
                            WikiHaptics.selection()
                            selection = $0.id
                        }
                    }
            }
            .task(id: sheet.file) {
                guard let file = sheet.file, let image = await MapRasterCache.shared.image(for: file), !Task.isCancelled else { return }
                loaded = (file, image)
            }
            .onChange(of: highlightPulse, initial: true) { _, _ in
                if !highlighted.isEmpty { scale = 1; pan = .zero }
            }
        } else {
            Label("暂无可用底图", systemImage: "map").foregroundStyle(Palette.secondaryInk)
        }
    }

    private func encounterLabels(_ pins: [MapPin]) -> [String: String] {
        guard let encounterConfigurations, let sizes = EncounterSizes.bundled else { return [:] }
        let rank = materialSaveProgress?.guildTasks?.battleRank
        return Dictionary(uniqueKeysWithValues: pins.compactMap { pin in
            guard pin.kind == .enemy || pin.kind == .rare,
                  let label = sizes.label(resource: pin.resource, point: pin.number, battleRank: rank,
                                          configurations: encounterConfigurations[pin.id, default: []]) else { return nil }
            return (pin.id, label)
        })
    }

    private func controls(hasPoints: Bool) -> some View {
        HStack(spacing: 6) {
            if hasPoints { pointPicker }
            Button("复位") {
                guard scale != 1 || pan != .zero else { return }
                WikiHaptics.selection()
                scale = 1
                pan = .zero
            }
                .buttonStyle(MapControlStyle())
        }
    }

    private var pointPicker: some View {
        Button {
            WikiHaptics.selection()
            choosingPoint = true
        } label: {
            Label("选点", systemImage: "mappin")
        }
        .buttonStyle(MapControlStyle(accented: true))
        .accessibilityIdentifier("map-point-picker")
    }

    @ViewBuilder private func legend(hasChests: Bool) -> some View {
        ForEach(MapPin.Kind.allCases, id: \.self) { kind in
            if kind != .chest || hasChests {
                Label(kind.title, systemImage: kind.icon).foregroundStyle(kind.legendColor)
            }
        }
    }

    private func filterLegend(_ visibleKinds: Set<MapPin.Kind>) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(MapPin.Kind.allCases, id: \.self) { kind in
                    let visible = visibleKinds.contains(kind)
                    Button {
                        WikiHaptics.selection()
                        var updated = visibleKinds
                        if !updated.insert(kind).inserted { updated.remove(kind) }
                        savedKinds = MapPin.Kind.allCases.filter { updated.contains($0) }
                            .map(\.rawValue).joined(separator: ",")
                    } label: {
                        Label(kind.title, systemImage: kind.icon)
                            .font(.caption.weight(visible ? .semibold : .regular))
                            .foregroundStyle(visible ? kind.legendColor : Palette.secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(visible ? kind.legendColor.opacity(0.12) : Palette.card, in: .capsule)
                            .overlay(Capsule().strokeBorder(visible ? kind.legendColor.opacity(0.5) : Palette.outline))
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(visible ? "已显示" : "已隐藏")
                    .accessibilityAddTraits(visible ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct AtlasSheet {
    let file: URL?
    let size: CGSize
    let points: [MapPin]
    @MainActor private static var sheets: [String: AtlasSheet] = [:]

    @MainActor static func cached(code: String) -> AtlasSheet? {
        if let sheet = sheets[code] { return sheet }
        guard let row = book.query("select image,width,height from map_sheet where code=?", [code]).first,
              let width = Double(row[1]), let height = Double(row[2]), width > 0, height > 0 else { return nil }
        let file = Bundle.main.url(forResource: row[0], withExtension: nil, subdirectory: "maps")
        let rows = book.query("""
            select m.marker,m.type,m.point,m.label,m.resource,m.u,m.v,
              exists(select 1 from point p join entry e on e.id=p.entry
                where p.map=m.map and p.marker=m.marker and e.kind='怪物'
                 and (e.fields like '%稀有怪%' or e.fields like '%首领%')),
              exists(select 1 from spawn s join entry e on e.id=s.config
                where m.type='enemy' and s.map=m.map and s.resource=m.resource and s.point=m.point
                and s.once_only=1 and s.origin='野外刷新' and exists (
                    select 1 from json_each(e.fields) f
                    where f.value->>0='怪物类型' and f.value->>1 like '%稀有怪%'
                ))
            from marker m where m.map in (select value from json_each(?1)) and m.type in ('enemy','dig','chest')
            order by m.map<>?2,m.map,m.point,m.type,m.marker
            """, [WikiMapIndex.shared.idsJSON(for: code), code])
        var seen = Set<String>()
        let byMarker = Dictionary(grouping: rows, by: { $0[0] })
        let points = rows.compactMap { row -> MapPin? in
            guard let u = Double(row[5]), let v = Double(row[6]),
                  seen.insert(row[0]).inserted else { return nil }
            let variants = byMarker[row[0], default: []]
            guard let kind = MapPin.Kind(rawValue: variants.contains(where: { $0[7] == "1" }) ? "rare" : row[1])
            else { return nil }
            return MapPin(id: row[0], kind: kind,
                          number: row[2], label: row[3], resource: row[4], u: u, v: v,
                          onceOnlyRare: variants.contains(where: { $0[8] == "1" }))
        }
        let sheet = AtlasSheet(file: file, size: CGSize(width: width, height: height), points: points)
        sheets[code] = sheet
        return sheet
    }
}

private actor MapRasterCache {
    static let shared = MapRasterCache()
    private let images = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]

    init() {
        images.totalCostLimit = 64 * 1024 * 1024
    }

    func image(for file: URL) async -> UIImage? {
        if let cached = images.object(forKey: file as NSURL) { return cached }
        if let task = loading[file] { return await task.value }

        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
                  let raster = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            else { return UIImage(contentsOfFile: file.path) }
            return UIImage(cgImage: raster)
        }
        loading[file] = task
        let image = await task.value
        loading[file] = nil
        if let image, let raster = image.cgImage {
            images.setObject(image, forKey: file as NSURL, cost: raster.bytesPerRow * raster.height)
        }
        return image
    }
}

private struct MapControlStyle: ButtonStyle {
    var accented = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(CodexType.small.weight(.semibold))
            .foregroundStyle(accented ? Palette.blue : Palette.ink)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minWidth: 42, minHeight: 28)
            .background(configuration.isPressed || accented ? Palette.selection : Palette.sidebar,
                        in: .rect(cornerRadius: 8))
            .codexOutline(selected: accented)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// The open data includes normalized point locations, independent of optional artwork.
private struct CoordinateGrid: View {
    var body: some View {
        Canvas { context, size in
            for i in 0...10 {
                let fraction = CGFloat(i) / 10
                let x = size.width * fraction, y = size.height * fraction
                var lines = Path()
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x, y: size.height))
                lines.move(to: CGPoint(x: 0, y: y))
                lines.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(lines, with: .color(.cyan.opacity(i % 5 == 0 ? 0.32 : 0.13)), lineWidth: 1)
            }
        }
    }
}

private struct MapSurface: View {
  let raster: UIImage?
  let imageSize: CGSize
  let points: [MapPin]
  let framingPoints: [MapPin]
  let highlighted: Set<String>
  let highlightPulse: Date?
  @Binding var selected: String
  @Binding var scale: Double
  @Binding var pan: CGSize
  let showsPointPicker: Bool
  var overviewTitle: String? = nil
  var encounterLabels: [String: String] = [:]
  @GestureState private var dragging: CGSize = .zero
  @GestureState private var magnification = 1.0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var activePulse: Date?
  private let pulseDuration = 0.85
  var body: some View {
    GeometryReader { geo in
      let minU = min(0, framingPoints.map(\.u).min() ?? 0)
      let maxU = max(1, framingPoints.map(\.u).max() ?? 1)
      let minV = min(0, framingPoints.map(\.v).min() ?? 0)
      let maxV = max(1, framingPoints.map(\.v).max() ?? 1)
      let fit = max(0, min(
        (geo.size.width - 22) / (imageSize.width * (maxU - minU)),
        (geo.size.height - 22) / (imageSize.height * (maxV - minV))))
      let z = min(8, max(1, scale * magnification))
      let w = imageSize.width * fit * z
      let h = imageSize.height * fit * z
      let limit = CGSize(
        width: max(0, (w * (maxU - minU) - geo.size.width + 22) / 2),
        height: max(0, (h * (maxV - minV) - geo.size.height + 22) / 2))
      let offset = boundedPan(adding: dragging, limit: limit)
      let x = geo.size.width / 2 - w * (minU + maxU) / 2 + offset.width
      let y = geo.size.height / 2 - h * (minV + maxV) / 2 + offset.height
      let activePins = highlighted.isEmpty ? Set([selected]) : highlighted
      Canvas { ctx, _ in
        for pin in points.sorted(by: { !activePins.contains($0.id) && activePins.contains($1.id) }) {
          let active = activePins.contains(pin.id)
          let radius: CGFloat = active ? 8 : (pin.onceOnlyRare ? 6 : 4)
          let rect = CGRect(x: x + w * pin.u - radius, y: y + h * pin.v - radius,
                            width: 2 * radius, height: 2 * radius)
          let shape = pin.kind == .chest ? Path(roundedRect: rect, cornerRadius: 2) : Path(ellipseIn: rect)
          var layer = ctx
          if !highlighted.isEmpty && !active { layer.opacity = 0.30 }
          layer.fill(shape, with: .color(pin.color))
          layer.stroke(
            shape, with: .color(active ? .white : .black.opacity(0.7)), lineWidth: active ? 3 : 1)
          if pin.onceOnlyRare {
            layer.draw(Text("!").font(.system(size: radius * 1.6, weight: .black)).foregroundStyle(.black),
                       at: CGPoint(x: rect.midX, y: rect.midY))
          }
          let viewport = CGRect(origin: .zero, size: geo.size)
          if viewport.contains(CGPoint(x: rect.midX, y: rect.midY)), let count = encounterLabels[pin.id] {
            let label = layer.resolve(Text(count).font(.system(size: 10, weight: .bold, design: .monospaced))
              .foregroundStyle(.white))
            let size = label.measure(in: geo.size)
            let width = size.width + 6
            let height = size.height + 2
            let left = min(max(0, rect.midX - width / 2), max(0, geo.size.width - width))
            let preferredY = rect.minY >= height + 1 ? rect.minY - height - 1 : rect.maxY + 1
            let top = min(preferredY, max(0, geo.size.height - height))
            let badge = CGRect(x: left, y: top, width: width, height: height)
            layer.fill(Path(roundedRect: badge, cornerRadius: 3), with: .color(.black.opacity(0.85)))
            layer.draw(label, at: CGPoint(x: badge.midX, y: badge.midY))
          }
        }
      }
        .overlay {
          if let activePulse, !reduceMotion, !highlighted.isEmpty {
            let pins = points.filter { highlighted.contains($0.id) }
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
              let progress = max(0, min(1, timeline.date.timeIntervalSince(activePulse) / pulseDuration))
              Canvas { ctx, _ in
                let radius = 9 + 15 * CGFloat(progress)
                for pin in pins {
                  let rect = CGRect(x: x + w * pin.u - radius, y: y + h * pin.v - radius,
                                    width: 2 * radius, height: 2 * radius)
                  ctx.stroke(Path(ellipseIn: rect), with: .color(pin.color.opacity(1 - progress)), lineWidth: 3)
                }
              }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          }
        }
        .background(alignment: .topLeading) {
          ZStack(alignment: .topLeading) {
            Color(red: 0.055, green: 0.105, blue: 0.13)
            if let raster {
              Image(uiImage: raster).resizable().frame(width: w, height: h)
                .position(x: x + w / 2, y: y + h / 2)
                .accessibilityHidden(true)
            } else {
              CoordinateGrid()
                .frame(width: w, height: h)
                .position(x: x + w / 2, y: y + h / 2)
                .accessibilityHidden(true)
            }
          }
        }
        .contentShape(Rectangle())
        .onTapGesture { point in
          let nearest = points.map {
            ($0.id, hypot(point.x - (x + w * $0.u), point.y - (y + h * $0.v)))
          }.min { $0.1 < $1.1 }
          if let nearest, nearest.1 < 30 {
            WikiHaptics.selection()
            selected = nearest.0
          }
        }
        .gesture(
          DragGesture(minimumDistance: 5).updating($dragging) { e, d, _ in d = e.translation }
            .onEnded { e in
              pan = boundedPan(adding: e.translation, limit: limit)
            }, including: scale > 1 ? .all : .subviews
        )
        .simultaneousGesture(
          MagnifyGesture().updating($magnification) { e, s, _ in s = e.magnification }
            .onEnded { e in scale = min(8, max(1, scale * e.magnification)) }
        )
        .onChange(of: limit) { _, bounds in
          pan = boundedPan(adding: .zero, limit: bounds)
        }
        .accessibilityLabel(overviewTitle ?? "子地图，\(points.count) 个点位")
        .accessibilityHint(overviewTitle != nil ? "双指缩放，放大后可拖动" :
          showsPointPicker ? "可使用选点按钮浏览每个点位" : "可在素材来源中选择要高亮的位置")
        .accessibilityValue(highlighted.isEmpty ? "" : "已高亮 \(points.filter { highlighted.contains($0.id) }.count) 个点位")
    }
    .task(id: highlightPulse) {
      guard let highlightPulse, !reduceMotion else {
        activePulse = nil
        return
      }
      let remaining = pulseDuration - Date.now.timeIntervalSince(highlightPulse)
      guard remaining > 0 else {
        activePulse = nil
        return
      }
      activePulse = highlightPulse
      do {
        try await Task.sleep(for: .seconds(remaining))
        if !Task.isCancelled { activePulse = nil }
      } catch {
        // A new selection replaces this pulse.
      }
    }
  }

  private func boundedPan(adding translation: CGSize, limit: CGSize) -> CGSize {
    CGSize(
      width: min(limit.width, max(-limit.width, pan.width + translation.width)),
      height: min(limit.height, max(-limit.height, pan.height + translation.height)))
  }
}
