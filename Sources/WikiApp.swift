import SwiftUI
import Network
import UniformTypeIdentifiers

enum Palette {
    static let blue = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.72, green: 0.81, blue: 0.96, alpha: 1)
        : UIColor(red: 31/255, green: 86/255, blue: 157/255, alpha: 1) })
    static let onBlue = adaptive(0xFFFFFF, 0x213144)
    static let ink = adaptive(0x1B1C1D, 0xE4E2E4)
    static let outline = adaptive(0xC4C6CD, 0x44474C)
    static let goldWash = adaptive(0xFBF1DF, 0x422F12)
    static let greenWash = adaptive(0xE4F4E6, 0x194022)
    static let tealWash = adaptive(0xE0F2EF, 0x11443E)
    static let purpleWash = adaptive(0xF1E6FC, 0x3C2553)
    static let redWash = adaptive(0xFAE7E9, 0x49242B)
    static let secondaryInk = adaptive(0x44474C, 0xC4C6CD)
    static let paper = adaptive(0xFBF9FA, 0x131315)
    static let sidebar = adaptive(0xF5F3F5, 0x1B1C1D)
    static let card = adaptive(0xFFFFFF, 0x1F2021)
    static let selection = adaptive(0xDCE8F8, 0x243447)
    static let gold = adaptive(0x76500D, 0xFFD388)
    static let green = adaptive(0x176A20, 0x7CF28B)
    static let teal = adaptive(0x1F6E65, 0x88E0D4)
    static let weaponArt = adaptive(0x6C3299, 0xDDB5FF)
    static let red = adaptive(0x923341, 0xFFB3BE)

    private static let itemInks: [Int: Color] = {
        // The game displays its linear RGBA bytes with gamma 2.2.
        let colors = Set(Catalog.nativeItemColors.values)
        return Dictionary(uniqueKeysWithValues: colors.map { rgb in
            if rgb == 0xFFFFFF { return (rgb, adaptive(0x1B1C1D, rgb)) }
            func displayChannel(_ byte: Int) -> Double { 255 * pow(Double(byte) / 255, 1 / 2.2) }
            let red = displayChannel((rgb >> 16) & 255)
            let green = displayChannel((rgb >> 8) & 255)
            let blue = displayChannel(rgb & 255)
            let dark = Int(red.rounded()) << 16 | Int(green.rounded()) << 8 | Int(blue.rounded())
            // Use the same hue at a readable brightness on the app's light cards.
            let brightness = (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255
            let scale = 0.60 - brightness * 0.16
            let light = Int(red * scale) << 16 | Int(green * scale) << 8 | Int(blue * scale)
            return (rgb, adaptive(light, dark))
        })
    }()

    static func referenceAccent(_ id: String?) -> Color? {
        guard let id else { return nil }
        let gameID = Catalog.accessoryGameID(id) ?? id
        return Catalog.nativeItemColors[gameID].flatMap { itemInks[$0] } ?? weaponAccent(id)
    }

    static func weaponColor(_ color: WeaponNameColor) -> Color {
        switch color {
        case .purple: weaponArt
        case .magenta: adaptive(0x97008F, 0xFF9EFF)
        case .yellow: adaptive(0x705700, 0xFFE56A)
        case .cyan: adaptive(0x00636C, 0x72F2FF)
        case .orange: adaptive(0x9A3E00, 0xFFAE6B)
        case .green: green
        case .red: adaptive(0xB31D1D, 0xFF9999)
        }
    }

    static func weaponAccent(_ id: String?) -> Color? {
        guard let id else { return nil }
        return Catalog.weaponNameColor(id).map(weaponColor)
    }

    static func weaponName(_ id: String?, fallback: Color = ink) -> Color {
        weaponAccent(id) ?? fallback
    }

    static func referenceTitle(_ title: String, id: String?, fallback: Color = ink) -> Text {
        if let id, id.hasPrefix("recipe:"), let equipment = Catalog.recipeEquipment[id] {
            for separator in [" → ", " · "] {
                let parts = title.components(separatedBy: separator)
                guard parts.count == 2 else { continue }
                let input = equipment.first { $0.isInput && $0.name == parts[0] }
                let output = equipment.first { !$0.isInput && $0.name == parts[1] }
                guard input != nil || output != nil else { continue }
                let first = Text(parts[0]).foregroundColor(input.flatMap { referenceAccent($0.id) } ?? fallback)
                let second = Text(parts[1]).foregroundColor(output.flatMap { referenceAccent($0.id) } ?? fallback)
                return Text("\(first)\(separator)\(second)").foregroundColor(fallback)
            }
            if let output = equipment.first(where: { !$0.isInput && $0.name == title }) {
                return Text(title).foregroundColor(referenceAccent(output.id) ?? fallback)
            }
        }
        return Text(title).foregroundColor(referenceAccent(id) ?? fallback)
    }

    static func weaponReferenceText(_ value: String) -> Text {
        var text = Text("")
        var name = ""
        for character in value {
            if "/／、：\n".contains(character) {
                let part = weaponReferenceName(name)
                text = Text("\(text)\(part)\(String(character))")
                name = ""
            } else {
                name.append(character)
            }
        }
        return Text("\(text)\(weaponReferenceName(name))")
    }

    private static func weaponReferenceName(_ name: String) -> Text {
        let key = name.trimmingCharacters(in: .whitespaces)
        guard let fill = Catalog.weaponFillsByName[key], let category = WeaponNameColor(rawValue: fill) else { return Text(name) }
        let color = weaponColor(category)
        return Text(name).foregroundColor(color)
    }

    static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { trait in
            let rgb = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

@main
struct RemnantWikiApp: App {
    var body: some Scene {
        WindowGroup { WikiRoot() }
    }
}

private struct Desk {
    static let firstPageSize = 36
    var query = ""
    var filter = ""
    var weaponColor: WeaponNameColor?
    var dissectionSort = Catalog.DissectionSort.name
    var myGuildTasks = false
    var route: Route?
    var listPosition: String?
    var listLimit = firstPageSize
    var presenting = false

    func criteria(favorites: Set<String>, activeGuildTasks: Set<String>? = nil) -> Catalog.Criteria {
        Catalog.Criteria(query: query, filter: filter, favorites: favorites, weaponColor: weaponColor,
                         activeGuildTasks: myGuildTasks ? (activeGuildTasks ?? []) : nil, dissectionSort: dissectionSort)
    }
}

private struct Visit {
    var module: Module
    var desk: Desk
}

enum WikiBookmarkTarget: Codable, Hashable {
    case article(id: String, weaponTree: Bool)
    case stage(String)
    case quest(String)

    var isQuest: Bool {
        if case .quest = self { return true }
        return false
    }

    fileprivate var normalizedMap: Self {
        guard case .article(let id, let weaponTree) = self, id.hasPrefix("map:") else { return self }
        return .article(id: "map:" + WikiMapIndex.shared.canonical(String(id.dropFirst(4))), weaponTree: weaponTree)
    }
}

struct WikiBookmark: Codable, Identifiable {
    let id: WikiBookmarkTarget
    let title: String
    let category: String

    init(id: WikiBookmarkTarget, title: String, category: String) {
        self.id = id
        self.title = title
        self.category = category
    }

    init(entry: Entry, weaponTree: Bool = false) {
        id = .article(id: entry.id, weaponTree: weaponTree)
        title = Catalog.title(entry)
        category = weaponTree ? "武器派生" : Module.forEntry(entry)?.rawValue ?? entry.kind
    }
}

@Observable
@MainActor
final class WikiBookmarks {
    private static let key = "wiki.bookmarks"
    private(set) var records: [WikiBookmark]

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([WikiBookmark].self, from: data) {
            var seen = Set<WikiBookmarkTarget>()
            records = saved.compactMap { record in
                let id = record.id.normalizedMap
                guard seen.insert(id).inserted else { return nil }
                return WikiBookmark(id: id, title: record.title, category: record.category)
            }
        } else {
            records = []
        }
    }

    var monsterNames: Set<String> { Set(records.filter { $0.category == "怪物" }.map(\.title)) }

    func contains(_ id: WikiBookmarkTarget) -> Bool {
        let id = id.normalizedMap
        return records.contains { $0.id == id }
    }

    func toggle(_ record: WikiBookmark) {
        let id = record.id.normalizedMap
        if let index = records.firstIndex(where: { $0.id == id }) {
            records.remove(at: index)
        } else {
            records.insert(WikiBookmark(id: id, title: record.title, category: record.category), at: 0)
        }
        save()
        WikiHaptics.selection()
    }

    func migrateMonsterFavorites(_ catalog: Catalog) {
        let defaults = UserDefaults.standard
        guard catalog.available, defaults.object(forKey: Self.key) == nil else { return }
        let names = Set((defaults.string(forKey: "monsterFavorites") ?? "").split(separator: "\n").map(String.init))
        let criteria = Catalog.Criteria(query: "", filter: "收藏", favorites: names)
        records = catalog.results(.monster, matching: criteria).compactMap {
            book.get($0.id).map { WikiBookmark(entry: $0) }
        }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}

struct WikiBookmarkButton: View {
    let record: WikiBookmark
    let bookmarks: WikiBookmarks

    var body: some View {
        let saved = bookmarks.contains(record.id)
        Button(saved ? "取消收藏" : "收藏", systemImage: saved ? "heart.fill" : "heart") {
            bookmarks.toggle(record)
        }
        .tint(saved ? Palette.adaptive(0xAF374E, 0xFF91A5) : Palette.blue)
        .accessibilityIdentifier(record.category == "怪物" ? "monster-bookmark" : "wiki-bookmark")
    }
}

private final class HomeReadingPosition {
    var offset: CGFloat = 0
}

private enum WikiTab: Hashable {
    case home, personal, shortcut(HomeCard)
}

struct WikiRoot: View {
    @State private var bookmarks = WikiBookmarks()
    @State private var shoppingStore = ShoppingStore()
    @AppStorage(TeammateSave.folderBookmarkKey) private var saveFolder = Data()
    @Environment(\.scenePhase) private var scenePhase
    @State private var localSave: TeammateSave?
    @State private var localBattle: GameBattleSnapshot?
    @State private var localAcquisition: GameItemAcquisition?
    @AppStorage("wiki.lanSavePairingCode") private var lanSaveCode = ""
    @AppStorage("wiki.lanSaveHost") private var lanSaveHost = ""
    @AppStorage("wiki.lanSaveEnabled") private var lanSaveEnabled = true
    @State private var lanSaves: [TeammateSave]?
    @State private var lanBattle: GameBattleSnapshot?
    @State private var lanAcquisition: GameItemAcquisition?
    @AppStorage("wiki.localAcquisitionSeen") private var localAcquisitionSeen = ""
    @AppStorage("wiki.lanAcquisitionSeen") private var lanAcquisitionSeen = ""
    @State private var acquisitionNotice: ItemAcquisitionNotice?
    @State private var acquisitionPinned = false
    @State private var reference: ReferencePresentation?
    @State private var referencePath: [Route] = []
    @State private var referenceQuest: String?
    @State private var referenceShopping = false
    @State private var referenceArticleStates: [Route: ArticleState] = [:]

    private enum ReferenceOrigin { case page, settings }
    private struct ReferencePresentation {
        let origin: ReferenceOrigin
        let route: Route
    }
    @State private var lanVersion: Data?
    @State private var lanSaveVersion: Data?
    @State private var lanStatus: String?
    @State private var showsLANSettings = false
    @State private var lanDraft = ""
    @State private var lanHostDraft = ""
    @State private var readingLatestSave = false
    @State private var gameSaveFolderPicker = false
    @State private var phoneGameFolderPicker = false
    @State private var gameSaveFolderError: String?
    @State private var saveRevision = 0
    @State private var showsShopping = false
    @State private var activeTab = WikiTab.home
    @State private var homeDestination: HomeCard?
    @AppStorage("wiki.shortcutTabs.v1") private var shortcutIDs = "module.怪物|module.素材|module.地图|skillLearning"
    @AppStorage("wiki.orderedShortcutTabs.v2") private var orderedShortcutIDs: String?
    @State private var homeReading = HomeReadingPosition()
    @State private var catalog: Catalog?
    @State private var walkthroughBookmark: WikiBookmarkTarget?
    @State private var walkthroughMaps: WalkthroughMapLinks?
    @State private var module = Module.monster
    @State private var desks: [Module: Desk] = [:]
    @State private var history: [Visit] = []
    @State private var articleStates: [Route: ArticleState] = [:]
    @State private var scroll: [Route: String] = [:]
    @State private var listVisible = true
    @FocusState private var searching: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private var desk: Desk { desks[module] ?? Desk() }
    private var hasSavedLANPairing: Bool { !lanSaveCode.isEmpty }
    private var usesLANSaves: Bool { lanSaveEnabled && hasSavedLANPairing }
    private var latestSave: TeammateSave? { usesLANSaves ? lanSaves?.first : localSave }
    private var latestSaveProgress: MaterialSaveProgress? { latestSave?.progress }
    private var currentBattle: GameBattleSnapshot? {
        // The game stops refreshing its file while the iPhone is showing the guide.
        guard usesLANSaves else { return localBattle }
        return lanBattle?.isRecent == true ? lanBattle : nil
    }
    private var currentAcquisition: GameItemAcquisition? {
        guard catalog != nil else { return nil }
        return usesLANSaves ? lanAcquisition : localAcquisition
    }

    private struct ProgressRequest: Equatable {
        let folder: Data
        let phase: ScenePhase
        let revision: Int
        let remote: Bool
    }

    private struct LANRequest: Equatable {
        let code: String
        let host: String
        let phase: ScenePhase
        let revision: Int
    }

    var body: some View {
        referenceLayer(.page) { originPage }
        .background(Palette.paper.ignoresSafeArea())
        .foregroundStyle(Palette.ink)
        .tint(Palette.blue)
        .onChange(of: currentAcquisition, initial: true) { _, batch in
            if let batch { showAcquisitionNotice(batch) }
        }
        .task(id: acquisitionNotice?.latestBatchID) {
            guard let id = acquisitionNotice?.latestBatchID else { return }
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, acquisitionNotice?.latestBatchID == id, !acquisitionPinned else { return }
            closeAcquisitionNotice()
        }
        .task {
            if catalog == nil {
                let loaded = Catalog()
                bookmarks.migrateMonsterFavorites(loaded)
                catalog = loaded
            }
        }
        .task(id: ProgressRequest(folder: saveFolder, phase: scenePhase, revision: saveRevision, remote: usesLANSaves)) {
            guard scenePhase == .active, !usesLANSaves else { return }
            let folder = saveFolder
            if folder.isEmpty {
                localSave = nil
                readingLatestSave = false
            } else {
                readingLatestSave = true
                let save = await Task.detached(priority: .userInitiated) {
                    try? TeammateSave.read(folderBookmark: folder).saves.first
                }.value
                if !Task.isCancelled {
                    localSave = save
                    if let save { shoppingStore.refreshTeammateNeeds(from: save) }
                    readingLatestSave = false
                }
            }
        }
        .task(id: LANRequest(code: usesLANSaves ? lanSaveCode : "", host: lanSaveHost,
                             phase: scenePhase, revision: saveRevision)) {
            guard scenePhase == .active, usesLANSaves, let pairing = try? LANSaveTransport.Pairing(code: lanSaveCode) else { return }
            await refreshLANSaves(pairing, host: lanSaveHost)
        }
        .task(id: ProgressRequest(folder: saveFolder, phase: scenePhase, revision: saveRevision, remote: usesLANSaves)) {
            guard scenePhase == .active, !usesLANSaves else { return }
            let folder = saveFolder
            if folder.isEmpty {
                localBattle = nil
                localAcquisition = nil
                return
            }
            while !Task.isCancelled {
                let live = await Task.detached(priority: .utility) {
                    GameLiveExports.read(folderBookmark: folder)
                }.value
                guard !Task.isCancelled else { return }
                if localBattle != live.battle { localBattle = live.battle }
                if localAcquisition != live.acquisition { localAcquisition = live.acquisition }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onChange(of: usesLANSaves, initial: true) { _, usesLAN in
            shoppingStore.usesLANTracking = usesLAN
        }
        .fileImporter(isPresented: $gameSaveFolderPicker, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                let bookmark = try GameMaterialTracking.bookmark(for: folder)
                applyLocalSaveFolder(bookmark)
            } catch {
                gameSaveFolderError = "无法读取这个文件夹，请重新选择。"
            }
        }
        .sheet(isPresented: $showsLANSettings, onDismiss: {
            if reference?.origin == .settings { dismissReference() }
        }) {
            referenceLayer(.settings) { lanSettings }
        }
        .environment(shoppingStore)
        .environment(bookmarks)
        .environment(\.materialSaveProgress, latestSaveProgress)
        .environment(\.guildSaveProgress, latestSave?.guildTasks)
        .environment(\.latestMaterialInventory, latestSaveProgress?.inventory)
        .environment(\.latestAccessoryRequestMembers, latestSaveProgress?.accessoryRequestMembers ?? [])
        .environment(\.sideQuestProgress, latestSave?.sideQuestProgress)
        .environment(\.chooseSideQuestSaveFolder, { gameSaveFolderPicker = true })
        .environment(\.openShoppingPage, OpenShoppingPageAction(perform: openShopping))
        .environment(\.sendMonsterTracking, sendMonsterTracking)
        .environment(\.sendShoppingTracking, SendShoppingTrackingAction(perform: sendShoppingTracking))
        .modifier(WikiDuoScreenContext())
    }

    private func referenceLayer<Base: View>(_ origin: ReferenceOrigin, @ViewBuilder base: () -> Base) -> some View {
        let route = reference?.origin == origin ? reference?.route : nil
        return ZStack {
            base()
                .opacity(route == nil ? 1 : 0)
                .allowsHitTesting(route == nil)
                .accessibilityHidden(route != nil)
            if let route, let catalog { referenceStack(route, catalog: catalog) }
        }
        .overlay(alignment: .top) {
            if let acquisitionNotice, let catalog, route == nil {
                ItemAcquisitionBanner(items: acquisitionNotice.items, catalog: catalog, onOpen: {
                    openAcquiredItem($0, from: origin)
                }, onClose: closeAcquisitionNotice)
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
        }
    }

    private func referenceStack(_ root: Route, catalog: Catalog) -> some View {
        ZStack {
            NavigationStack(path: $referencePath) {
                referenceArticle(root, catalog: catalog)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("返回", systemImage: "chevron.backward", action: dismissReference)
                                .accessibilityIdentifier("wiki-back")
                        }
                    }
                    .navigationDestination(for: Route.self) { route in referenceArticle(route, catalog: catalog) }
            }
            .opacity(referenceQuest == nil && !referenceShopping ? 1 : 0)
            .allowsHitTesting(referenceQuest == nil && !referenceShopping)
            .accessibilityHidden(referenceQuest != nil || referenceShopping)

            if let id = referenceQuest {
                guide(catalog, directory: true, destination: .quest(id)) { referenceQuest = nil }
                    .opacity(referenceShopping ? 0 : 1)
                    .allowsHitTesting(!referenceShopping)
                    .accessibilityHidden(referenceShopping)
            }
            if referenceShopping {
                ShoppingPage(catalog: catalog, latestSave: latestSave, refreshSave: { saveRevision += 1 },
                             readPreparationSave: readPreparationSave) {
                    referenceShopping = false
                }
            }
        }
        .environment(\.openShoppingPage, OpenShoppingPageAction { referenceShopping = true })
    }

    @ViewBuilder private func referenceArticle(_ route: Route, catalog: Catalog) -> some View {
        if let entry = catalog.entry(for: route.id) {
            article(entry, route: route, catalog: catalog, open: { requested in
                guard let linked = catalog.visibleRoute(requested), linked != route else { return }
                referencePath.append(linked)
            }, openQuest: { id in referenceQuest = id }, referencePreview: true)
                .navigationTitle(entry.name)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func openReference(_ route: Route, from origin: ReferenceOrigin) {
        guard catalog?.entry(for: route.id) != nil else { return }
        WikiHaptics.selection()
        searching = false
        referencePath.removeAll()
        reference = ReferencePresentation(origin: origin, route: route)
    }

    private func dismissReference() {
        reference = nil
        referencePath.removeAll()
        referenceQuest = nil
        referenceShopping = false
        referenceArticleStates.removeAll()
    }

    @MainActor private func readPreparationSave() async -> TeammateSave? {
        if usesLANSaves {
            guard let pairing = try? LANSaveTransport.Pairing(code: lanSaveCode) else { return nil }
            guard let endpoint = try? await saveEndpoint(pairing, host: lanSaveHost) else { return nil }
            guard !Task.isCancelled,
                  let response = try? await LANSaveTransport.fetch(from: endpoint, pairing: pairing, version: nil,
                                                                  includesTracking: false)
            else { return nil }
            return await Task.detached(priority: .userInitiated) {
                try? TeammateSave.readLANSnapshot(response).first
            }.value
        }
        let folder = saveFolder
        guard !folder.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? TeammateSave.read(folderBookmark: folder).saves.first
        }.value
    }

    private func saveEndpoint(_ pairing: LANSaveTransport.Pairing, host: String) async throws -> NWEndpoint {
        if !host.isEmpty { return LANSaveTransport.directEndpoint(host: host) }
        return try await LANSaveTransport.discover(pairing)
    }

    @MainActor private func refreshLANSaves(_ pairing: LANSaveTransport.Pairing, host: String) async {
        var endpoint: NWEndpoint?
        while !Task.isCancelled {
            if lanBattle?.isRecent == false { lanBattle = nil }
            do {
                if endpoint == nil {
                    endpoint = try await saveEndpoint(pairing, host: host)
                }
                guard !Task.isCancelled, let endpoint else { return }
                if let bytes = try await LANSaveTransport.fetch(from: endpoint, pairing: pairing, version: lanVersion) {
                    let previousSaveVersion = lanSaveVersion
                    let (saves, saveVersion, tracking, live, version) = try await Task.detached(priority: .userInitiated) {
                        let snapshot = try PropertyListDecoder().decode(LANSaveTransport.Snapshot.self, from: bytes)
                        let saveVersion = LANSaveTransport.version(of: snapshot.saves)
                        let saves = previousSaveVersion == saveVersion ? nil : (try? TeammateSave.readLANSnapshot(snapshot.saves)) ?? []
                        let tracking = snapshot.tracking.flatMap { try? GameMaterialTracking.decode($0) }
                        let battle = snapshot.battle.flatMap(GameBattleSnapshot.decode)
                        let acquisition = snapshot.acquisition.flatMap(GameItemAcquisition.decode)
                        return (saves, saveVersion, tracking, GameLiveExports(battle: battle, acquisition: acquisition),
                                LANSaveTransport.version(of: bytes))
                    }.value
                    guard !Task.isCancelled else { return }
                    if let saves { lanSaves = saves }
                    lanSaveVersion = saveVersion
                    lanVersion = version
                    lanBattle = live.battle
                    lanAcquisition = live.acquisition
                    shoppingStore.updateLANTracking(tracking)
                }
                guard !Task.isCancelled else { return }
                if let save = lanSaves?.first { shoppingStore.refreshTeammateNeeds(from: save) }
                lanStatus = lanSaves?.isEmpty == true ? LANSaveTransport.SyncError.noSaves.errorDescription : nil
            } catch {
                guard !Task.isCancelled else { return }
                endpoint = nil
                lanStatus = (error as? LANSaveTransport.SyncError)?.errorDescription
                    ?? LANSaveTransport.SyncError.unavailable.errorDescription
            }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func useLocalSaves() {
        lanSaveEnabled = false
        lanSaves = nil
        lanBattle = nil
        lanAcquisition = nil
        lanVersion = nil
        lanSaveVersion = nil
        shoppingStore.updateLANTracking(nil)
        lanStatus = nil
    }

    @MainActor private func sendMonsterTracking(_ configuration: Int) async throws -> String {
        let command = try GameMonsterTrackRequest(configuration: configuration)
        if usesLANSaves {
            let (endpoint, pairing) = try await trackingEndpoint()
            try await LANSaveTransport.track(command, on: endpoint, pairing: pairing)
            return "已发送到 Mac。进入游戏后加入怪物追踪列表。"
        }
        let folder = saveFolder
        guard !folder.isEmpty else { throw GameMonsterTrackRequest.TrackError.selectFolder }
        try await Task.detached(priority: .userInitiated) { try command.enqueue(folderBookmark: folder) }.value
        return "已发送到本机。回到游戏后加入怪物追踪列表。"
    }

    @MainActor private func trackingEndpoint() async throws -> (NWEndpoint, LANSaveTransport.Pairing) {
        let pairing = try LANSaveTransport.Pairing(code: lanSaveCode)
        let host = lanSaveHost
        if !host.isEmpty { return (LANSaveTransport.directEndpoint(host: host), pairing) }
        let endpoint = try await LANSaveTransport.discover(pairing)
        return (endpoint, pairing)
    }

    @MainActor private func sendShoppingTracking(_ items: [ShoppingItem], _ configurations: [Int: Set<String>]) async throws -> String {
        let roster = Dictionary(latestSave?.teammates.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first })
        var targets: [String: [String: Int]] = [:]
        for item in items where item.hunt == nil {
            guard item.id.hasPrefix("item:"), let key = UInt32(item.id.dropFirst("item:".count)), key > 0 else { continue }
            var goals: [String: Int] = [:]
            let manual = item.teammateCoverage?.manualTarget(fallback: item.quantity) ?? item.quantity
            if manual > 0 || item.unknown { goals["wiki"] = min(Int(Int32.max), max(1, manual)) }
            for (member, missing) in item.teammateCoverage?.quantities ?? [:] where missing > 0 && (0..<404).contains(member) {
                let need = roster[member]?.needs.first { $0.id == item.id }
                if need?.missing == 0 { continue }
                goals["member:\(member)"] = min(Int(Int32.max), need?.target ?? missing)
            }
            if !goals.isEmpty { targets[String(key), default: [:]].merge(goals, uniquingKeysWith: max) }
        }
        let huntIDs = Set(items.filter { $0.hunt != nil }.map(\.id))
        var monsterMaterials: [String: [String]] = [:]
        var activeConfigurations: Set<Int> = []
        for (configuration, ids) in configurations {
            if !ids.isDisjoint(with: huntIDs) {
                activeConfigurations.insert(configuration)
                continue
            }
            let materialIDs = ids.filter { $0.hasPrefix("item:") }
                .map { String($0.dropFirst("item:".count)) }.filter { targets[$0] != nil }
            guard !materialIDs.isEmpty else { continue }
            activeConfigurations.insert(configuration)
            monsterMaterials[String(configuration)] = materialIDs.sorted()
        }
        let command = try GameMaterialTrackRequest(items: targets, configurations: activeConfigurations,
                                                   monsterMaterials: monsterMaterials)
        if usesLANSaves {
            let (endpoint, pairing) = try await trackingEndpoint()
            try await LANSaveTransport.track(command, on: endpoint, pairing: pairing)
            return "已发送到 Mac。游戏载入后会导入素材和怪物。"
        }
        let folder = saveFolder
        guard !folder.isEmpty else { throw GameMonsterTrackRequest.TrackError.selectFolder }
        try await Task.detached(priority: .userInitiated) { try command.enqueue(folderBookmark: folder) }.value
        return "已发送到本机。回到游戏后会导入素材和怪物。"
    }

    private func applyLocalSaveFolder(_ bookmark: Data) {
        gameSaveFolderError = nil
        localSave = nil
        localBattle = nil
        localAcquisition = nil
        useLocalSaves()
        saveFolder = bookmark
        saveRevision += 1
    }

    private func openLANSettings() {
        lanDraft = ""
        lanHostDraft = lanSaveHost
        showsLANSettings = true
    }

    private var lanSettings: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(hasSavedLANPairing ? "配对码已保存，留空即可" : "粘贴 Mac 配对码", text: $lanDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Mac 地址（留空自动连接）", text: $lanHostDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("连接并读取存档") {
                        let enteredCode = lanDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        let code = enteredCode.isEmpty ? lanSaveCode : enteredCode
                        let host = lanHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard (try? LANSaveTransport.Pairing(code: code)) != nil else {
                            lanStatus = LANSaveTransport.SyncError.pairingCode.errorDescription
                            return
                        }
                        if code != lanSaveCode || host != lanSaveHost {
                            lanSaves = nil
                            lanBattle = nil
                            lanVersion = nil
                            lanSaveVersion = nil
                            shoppingStore.updateLANTracking(nil)
                            lanSaveCode = code
                        }
                        lanSaveHost = host
                        lanSaveEnabled = true
                        lanStatus = nil
                        saveRevision += 1
                        lanDraft = ""
                    }
                    .disabled(!hasSavedLANPairing && lanDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("连接 Mac")
                } footer: {
                    Text("留空会自动查找已配对的 Mac。找不到时可填写 Mac 的局域网地址。")
                }
                if let lanStatus {
                    Section("状态") { Text(lanStatus) }
                } else if usesLANSaves {
                    Section("状态") {
                        if let latest = lanSaves?.first {
                            LabeledContent("Mac 最新存档", value: latest.date.formatted(date: .abbreviated, time: .shortened))
                        } else {
                            ProgressView("正在寻找 Mac")
                        }
                    }
                }
                Section {
                    Button("选择本机游戏文件夹", systemImage: "folder") { phoneGameFolderPicker = true }
                    if usesLANSaves && !saveFolder.isEmpty {
                        Button("切换到本机存档", action: useLocalSaves)
                    }
                } header: {
                    Text("iPhone 本机")
                } footer: {
                    Text(gameSaveFolderError ?? "在「我的 iPhone」里选择《最后的神迹》的整个游戏文件夹，图鉴就能读取本机存档和当前敌人。")
                }
            }
            .navigationTitle("存档与战斗同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { showsLANSettings = false } }
            .fileImporter(isPresented: $phoneGameFolderPicker, allowedContentTypes: [.folder]) { result in
                do {
                    applyLocalSaveFolder(try GameBattleSnapshot.gameFolderBookmark(for: result.get()))
                } catch GameBattleSnapshot.FolderError.chooseGameFolder {
                    gameSaveFolderError = "请选择包含 save 的游戏文件夹。"
                } catch {
                    if (error as NSError).code != NSUserCancelledError {
                        gameSaveFolderError = "无法访问这个文件夹，请重新选择。"
                    }
                }
            }
        }
    }

    @ViewBuilder private var originPage: some View {
        if let catalog, catalog.available {
            TabView(selection: tabSelection) {
                Tab("首页", systemImage: "house", value: WikiTab.home) {
                    layers(catalog, tab: .home) {
                        ZStack {
                            WikiHome(catalog: catalog, reading: homeReading, open: openModule,
                                     battle: currentBattle, openBattleEnemy: openBattleEnemy,
                                     currentMap: latestSaveProgress?.maps.currentMap,
                                     openWalkthrough: { show(.walkthrough) }, openQuests: { show(.quests) },
                                     openSideQuest: { openWalkthrough(catalog, destination: .quest($0)) },
                                     openEbook: { show(.ebook($0)) }, recentBookmarks: Array(bookmarks.records.prefix(5)),
                                     openShopping: { show(.shopping) }, openTeammateNeeds: { show(.teammateNeeds) },
                                     openTraining: { show(.training) }, openGuildBooks: { show(.guildBooks) },
                                     openFormationAcquisition: { show(.formationAcquisition) },
                                     openSaveEditor: { show(.saveEditor) },
                                     openParty: { show(.party) }, openSkills: { show(.skills) }, openUnits: { show(.units) },
                                     openFavorites: { show(.favorites) },
                                     openBookmark: { openBookmark($0, catalog: catalog) }) { id, _ in
                                navigate(Route(id: id))
                            }
                            .opacity(homeDestination == nil ? 1 : 0)
                            .allowsHitTesting(homeDestination == nil)
                            .accessibilityHidden(homeDestination != nil)
                            if let homeDestination { screen(homeDestination, catalog: catalog) }
                        }
                    }
                }
                ForEach(shortcutCards) { card in
                    Tab(card.tabTitle, systemImage: card.icon, value: WikiTab.shortcut(card)) {
                        layers(catalog, tab: .shortcut(card)) { screen(card, catalog: catalog) }
                    }
                }
                Tab("我的", systemImage: "person.crop.circle", value: WikiTab.personal) {
                    ShortcutSettings(cards: shortcutCards, openLANSettings: openLANSettings) { cards in
                        orderedShortcutIDs = cards.map(\.id).joined(separator: "|")
                    }
                }
            }
            .tabViewStyle(.tabBarOnly)
        } else if catalog != nil {
            ContentUnavailableView("图鉴资料无法载入", systemImage: "externaldrive.badge.exclamationmark")
        } else {
            ProgressView("读取离线图鉴").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func openShopping() {
        WikiHaptics.selection()
        searching = false
        showsShopping = true
    }

    private var shortcutCards: [HomeCard] {
        guard let orderedShortcutIDs else {
            // Earlier versions stored visibility and displayed tabs in catalog order.
            let enabled = Set(shortcutIDs.split(separator: "|").map(String.init))
            return HomeCard.defaultOrder.filter { enabled.contains($0.id) }
        }
        var available = Dictionary(uniqueKeysWithValues: HomeCard.defaultOrder.map { ($0.id, $0) })
        return orderedShortcutIDs.split(separator: "|").compactMap { available.removeValue(forKey: String($0)) }
    }

    private var tabSelection: Binding<WikiTab> {
        Binding(get: { activeTab }, set: { tab in
            clearOverlays()
            history.removeAll()
            homeDestination = nil
            activeTab = tab
            if case .shortcut(.module(let target)) = tab { module = target }
            WikiHaptics.selection()
        })
    }

    private func clearOverlays() {
        searching = false
        dismissReference()
        walkthroughBookmark = nil
        showsShopping = false
    }

    private func layers<Base: View>(_ catalog: Catalog, tab: WikiTab, @ViewBuilder base: () -> Base) -> some View {
        let shopping = activeTab == tab && showsShopping
        let reader = activeTab == tab ? walkthroughBookmark : nil
        return ZStack {
            base().opacity(shopping || reader != nil ? 0 : 1)
                .allowsHitTesting(!shopping && reader == nil).accessibilityHidden(shopping || reader != nil)
            if let reader {
                guide(catalog, directory: reader.isQuest, destination: reader) {
                    walkthroughBookmark = nil
                }
                .opacity(shopping ? 0 : 1).allowsHitTesting(!shopping).accessibilityHidden(shopping)
            }
            if shopping {
                ShoppingPage(catalog: catalog, latestSave: latestSave, refreshSave: { saveRevision += 1 },
                             readPreparationSave: readPreparationSave) {
                    showsShopping = false
                }
            }
        }
    }

    @ViewBuilder private func guide(_ catalog: Catalog, directory: Bool, destination: WikiBookmarkTarget? = nil,
                                    close: @escaping () -> Void) -> some View {
        if let content = WalkthroughContent.bundled {
            if let walkthroughMaps {
                WalkthroughView(content: content, maps: walkthroughMaps, bookmarks: bookmarks, directory: directory,
                                destination: destination, close: close) { route, open, openQuest in
                    if let route = catalog.visibleRoute(route), let entry = catalog.entry(for: route.id) {
                        article(entry, route: route, catalog: catalog, open: open, openQuest: openQuest)
                    }
                }
            } else {
                ProgressView().task { walkthroughMaps = catalog.walkthroughMapLinks() }
            }
        } else {
            ContentUnavailableView("攻略资料无法载入", systemImage: "book.closed")
                .overlay(alignment: .bottom) { Button("返回", action: close) }
        }
    }

    @ViewBuilder private func screen(_ card: HomeCard, catalog: Catalog) -> some View {
        switch card {
        case .module(let tab): NavigationStack { workspace(catalog, tab: tab) }
        case .quests, .walkthrough: guide(catalog, directory: card == .quests, close: returnHome)
        case .favorites: favoritesPage(catalog)
        case .teammateNeeds, .skills, .units, .party:
            TeammateNeedsPage(catalog: catalog, mode: card == .party ? .party : card == .units ? .units : card == .skills ? .skills : .needs,
                              close: returnHome, usesLANSaves: usesLANSaves, lanSaves: lanSaves, lanStatus: lanStatus,
                              openLANSettings: openLANSettings, refreshLAN: { saveRevision += 1 },
                              useLocalSaves: useLocalSaves) { route, open in
                if let route = catalog.visibleRoute(route), let entry = catalog.entry(for: route.id) {
                    article(entry, route: route, catalog: catalog, open: open)
                }
            }
        case .shopping:
            ShoppingPage(catalog: catalog, latestSave: latestSave, refreshSave: { saveRevision += 1 },
                         readPreparationSave: readPreparationSave, back: returnHome)
        case .training:
            TrainingPage(catalog: catalog, allies: latestSave?.skillSquads.filter { !$0.isEmpty }.count ?? 1,
                         openMonster: { openReference(Route(id: $0), from: .page) }, progress: latestSaveProgress, close: returnHome,
                         refresh: { saveRevision += 1 })
        case .guildBooks:
            GuildBookGuidePage(catalog: catalog, save: latestSave, close: returnHome, refresh: { saveRevision += 1 }) { route, open in
                if let route = catalog.visibleRoute(route), let entry = catalog.entry(for: route.id) {
                    article(entry, route: route, catalog: catalog, open: open)
                }
            }
        case .formationAcquisition:
            FormationAcquisitionPage(catalog: catalog, save: latestSave, close: returnHome,
                                     refresh: { saveRevision += 1 },
                                     openQuest: { openWalkthrough(catalog, destination: .quest($0)) }) { route, open in
                if let route = catalog.visibleRoute(route), let entry = catalog.entry(for: route.id) {
                    article(entry, route: route, catalog: catalog, open: open)
                }
            }
        case .saveEditor:
            SaveEditorPage(close: returnHome)
        case .ebook(let page):
            EbookReferenceView(page: page, close: returnHome, openQuest: { openWalkthrough(catalog, destination: .quest($0)) }) {
                navigate(Route(id: $0))
            }
        }
    }

    private func workspace(_ catalog: Catalog, tab: Module) -> some View {
        WorkspaceLayout { proxy, regular in
            let region = proxy.wikiActiveFoldFrame
            let fold = region.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
            let split = regular && proxy.size.width >= 550 && fold == nil
            let presenting = desks[tab]?.presenting == true
            let canGoBack = tab == module && (!history.isEmpty || (!split && fold == nil && presenting))

            Group {
                if let fold {
                    folded(fold, size: proxy.size, catalog: catalog, tab: tab)
                } else if split {
                    HStack(spacing: 0) {
                        if listVisible {
                            list(catalog, tab: tab)
                                .frame(width: min(textSize.isAccessibilitySize ? 310 : 252, proxy.size.width * 0.40))
                            Divider()
                        }
                        detail(catalog, tab: tab)
                    }
                } else if presenting {
                    compactCatalogDetail(catalog, tab: tab)
                } else {
                    list(catalog, tab: tab)
                }
            }
            .navigationTitle(tab == .myEquipment ? tab.rawValue : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.visible, for: .navigationBar)
            .toolbar {
                if tab == .myEquipment {
                    WikiTrailingToolbarItem {
                        Button("读取最新存档", systemImage: "arrow.clockwise") { saveRevision += 1 }
                    }
                }
                if canGoBack {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("返回", systemImage: "chevron.backward", action: back)
                            .accessibilityIdentifier("wiki-back")
                    }
                }
                if split {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(listVisible ? "收起列表" : "展开列表",
                               systemImage: listVisible ? "sidebar.left" : "sidebar.leading") {
                            if listVisible, let route = displayedRoute(catalog, tab: tab) {
                                select(route, module: tab)
                            }
                            listVisible.toggle()
                            WikiHaptics.selection()
                        }
                        .accessibilityIdentifier("toggle-sidebar")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("首页", systemImage: "house", action: returnHome)
                        .accessibilityIdentifier("wiki-home")
                }
            }
        }
        .background(Palette.paper)
    }

    @ViewBuilder
    private func folded(_ fold: CGRect, size: CGSize, catalog: Catalog, tab: Module) -> some View {
        if fold.height > fold.width {
            HStack(spacing: 0) {
                list(catalog, tab: tab).frame(width: fold.minX)
                Color.clear.frame(width: fold.width).allowsHitTesting(false).accessibilityHidden(true)
                detail(catalog, tab: tab).frame(width: max(0, size.width - fold.maxX))
            }
        } else {
            VStack(spacing: 0) {
                detail(catalog, tab: tab).padding(.bottom, WikiPaneStyle.foldSpacing).frame(height: fold.minY)
                Color.clear.frame(height: fold.height).allowsHitTesting(false).accessibilityHidden(true)
                list(catalog, tab: tab).padding(.top, WikiPaneStyle.foldSpacing)
                    .frame(height: max(0, size.height - fold.maxY))
            }
        }
    }

    private func list(_ catalog: Catalog, tab current: Module) -> some View {
        let desk = desks[current] ?? Desk()
        let criteria = listCriteria(current)
        let results = catalog.results(current, matching: criteria, progress: latestSaveProgress)
        let activeRoute = (current == .shop || current == .myEquipment
            ? displayedRoute(catalog, tab: current) : retainedRoute(desk, criteria: criteria)) ?? results.first.flatMap {
            catalog.visibleRoute(Route(id: $0.id, weaponTree: current == .weaponTree))
        }
        let activeName = current == .monster
            ? (desk.route.flatMap { book.get($0.id)?.name } ?? results.first?.name)
            : nil
        return VStack(spacing: WikiPaneStyle.sidebarSpacing) {
            HStack {
                Image(systemName: "magnifyingglass").font(CodexType.body).foregroundStyle(Palette.secondaryInk).accessibilityHidden(true)
                TextField(current.placeholder, text: Binding(
                    get: { desks[current]?.query ?? "" },
                    set: { query in updateList(current) { $0.query = query } }
                ), prompt: Text(current.placeholder).foregroundStyle(Palette.secondaryInk))
                    .font(CodexType.small).focused($searching).autocorrectionDisabled().accessibilityIdentifier("wiki-search")
                if !desk.query.isEmpty {
                    Button { updateList(current) { $0.query = "" } } label: {
                        Image(systemName: "xmark.circle.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel("清除搜索")
                }
            }
            .padding(.leading, 10).padding(.trailing, 4)
            .frame(minHeight: 38).background(Palette.card, in: .rect(cornerRadius: 8))
            .codexOutline().padding(.horizontal, WikiPaneStyle.sidebarInset)
            if let filters = catalog.filters[current], !filters.isEmpty {
                HStack(spacing: 6) {
                    if current == .weapon {
                        weaponColorMenu(selection: desk.weaponColor).padding(.leading, 8)
                    } else if current == .monsterDissection {
                        dissectionSortMenu(desk.dissectionSort).padding(.leading, WikiPaneStyle.sidebarInset)
                    } else if current == .guildTask {
                        Button("我的任务") {
                            updateList(.guildTask) { $0.myGuildTasks.toggle() }
                        }
                        .codexChip(active: desk.myGuildTasks)
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(desk.myGuildTasks ? .isSelected : [])
                        .accessibilityIdentifier("guild-my-tasks")
                        .padding(.leading, WikiPaneStyle.sidebarInset)
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 6) {
                            ForEach([""] + filters, id: \.self) { filter in
                                let selected = filter == desk.filter
                                Button {
                                    updateList(current) { $0.filter = filter }
                                } label: {
                                    if current == .shop && filter.isEmpty { Text("全部商店") }
                                    else { filterLabel(filter, selected: selected) }
                                }
                                .codexChip(active: selected)
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(filter == desk.filter ? .isSelected : [])
                            }
                        }
                        .padding(.leading, current == .weapon || current == .guildTask || current == .monsterDissection
                                 ? 0 : WikiPaneStyle.sidebarInset)
                        .padding(.trailing, WikiPaneStyle.sidebarInset)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .scrollIndicators(.hidden)
                }
            }
            if current == .guildTask {
                let materials = catalog.guildMaterials(for: results)
                let hunts = catalog.guildHunts(for: results, progress: latestSave?.guildTasks)
                GuildCartAddMenu(materials: materials, hunts: hunts) { items in
                    shoppingStore.add(items, asMinimum: true)
                    WikiHaptics.selection()
                    AccessibilityNotification.Announcement("本类目标已加入购物车").post()
                } label: {
                    Label("本类目标加入购物车", systemImage: "cart.badge.plus")
                        .font(CodexType.small.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("guild-add-category-materials")
                .padding(.horizontal, WikiPaneStyle.sidebarInset)
            }
            if desk.myGuildTasks && latestSave?.guildTasks == nil {
                if usesLANSaves ? lanStatus == nil && lanSaves == nil : readingLatestSave {
                    ProgressView("正在读取最新存档")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("读取游戏存档", systemImage: "folder")
                    } description: {
                        Text(usesLANSaves ? (lanStatus ?? "Mac 存档中没有可用的公会任务信息。")
                             : (gameSaveFolderError ?? (saveFolder.isEmpty ? "选择游戏文件夹以读取最新存档。" : "未能读取有效的公会任务存档。")))
                    } actions: {
                        Button("Mac 局域网存档", action: openLANSettings)
                        Button("选择存档文件夹") { gameSaveFolderPicker = true }
                            .accessibilityIdentifier("guild-save-folder")
                    }
                }
            } else if current == .shop && desk.filter == ShopDirectory.purchasableFilter && latestSave == nil {
                ContentUnavailableView("暂无可用存档", systemImage: "storefront",
                                       description: Text("读取存档后可查看当前可购买的商品。"))
            } else if current == .myEquipment && latestSave == nil {
                if usesLANSaves ? lanStatus == nil && lanSaves == nil : readingLatestSave {
                    ProgressView("正在读取最新存档").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("读取游戏存档", systemImage: "folder")
                    } description: {
                        Text("选择存档来源后即可查看持有的装备。")
                    } actions: {
                        Button("Mac 局域网存档", action: openLANSettings)
                        Button("选择存档文件夹") { gameSaveFolderPicker = true }
                    }
                }
            } else if current == .myEquipment && results.isEmpty && desk.query.isEmpty && desk.filter.isEmpty {
                ContentUnavailableView("存档中没有可显示的装备", systemImage: current.icon)
            } else if results.isEmpty && desk.myGuildTasks && desk.query.isEmpty && desk.filter.isEmpty {
                ContentUnavailableView("没有进行中的公会任务", systemImage: "scroll")
            } else if results.isEmpty {
                ContentUnavailableView("没有匹配的条目", systemImage: "magnifyingglass")
            } else {
                ScrollView {
                    LazyVStack(spacing: WikiPaneStyle.sidebarSpacing) {
                        ForEach(Array(results.prefix(desk.listLimit).enumerated()), id: \.element.id) { index, entry in
                            if current == .shop {
                                let city = entry.shopCity
                                if index == 0 || city != results[index - 1].shopCity {
                                    Text(city)
                                        .font(CodexType.title)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 4)
                                        .accessibilityAddTraits(.isHeader)
                                }
                            }
                            Button {
                                guard let route = catalog.visibleRoute(Route(id: entry.id, weaponTree: current == .weaponTree)) else { return }
                                WikiHaptics.selection()
                                if current == .monster, route != activeRoute { scroll.removeValue(forKey: route) }
                                select(route, module: current)
                            } label: {
                                let rowID = current == .myEquipment ? catalog.visibleRoute(Route(id: entry.id))?.id : entry.id
                                let selected = activeRoute?.id == rowID || (activeName != nil && activeName == entry.name)
                                HStack(spacing: 6) {
                                    if current == .monster {
                                        MonsterPortrait(config: entry.id, size: 32)
                                    } else if current == .monsterDissection, let capture = catalog.dissection(entry.id) {
                                        MonsterPortrait(config: capture.portrait ?? "", size: 32)
                                    } else if current == .character {
                                        CharacterPortrait(entryID: entry.id, size: 36)
                                    } else if current == .weapon || current == .weaponTree || current == .myEquipment {
                                        WeaponThumbnail(entryID: entry.id, size: 32,
                                                        fallbackSymbol: entry.isShield ? "shield" : entry.isAccessory ? "rosette" : "hammer")
                                    } else if current != .accessory {
                                        Image(systemName: current.icon)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(Palette.blue)
                                            .frame(width: 27, height: 27)
                                            .background(Palette.selection, in: .rect(cornerRadius: 6))
                                            .accessibilityHidden(true)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        let growthTags = current == .accessory ? Catalog.accessoryGrowthTags(entry.id) : []
                                        let titleLayout = growthTags.isEmpty
                                            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
                                            : AnyLayout(AccessoryTagLayout())
                                        titleLayout {
                                            ReferenceItemTitle(title: entry.name, id: entry.id).font(CodexType.body.weight(.semibold))
                                            if current == .weapon, let direction = entry.weaponArtDirection {
                                                WeaponArtDirectionBadges(direction: direction)
                                            }
                                            ForEach(growthTags, id: \.self) { tag in
                                                CodexBadge(title: tag, tone: .teal)
                                            }
                                            if current == .monster {
                                                MonsterMarkBadges(marks: catalog.monsterMarks(named: entry.name))
                                            }
                                            if current == .monsterDissection, let capture = catalog.dissection(entry.id) {
                                                MonsterMarkBadges(marks: capture.marks)
                                            }
                                            if current == .material {
                                                MaterialLimitBadge(item: entry.id)
                                                MaterialProgressBadge(item: entry.id)
                                            }
                                            if current == .guildTask, latestSave?.guildTasks?.locked.contains(entry.id) == true {
                                                CodexBadge(title: "任务未解锁", tone: .gold, symbol: "lock.fill", iconOnly: true)
                                                    .accessibilityIdentifier("guild-task-locked")
                                            }
                                            if current == .weapon || current == .accessory {
                                                EquipmentLimitBadge(id: entry.id)
                                                let gameID = current == .accessory ? Catalog.accessoryGameID(entry.id) : nil
                                                MaterialProgressBadge(equipment: gameID ?? entry.id)
                                            }
                                            if current == .accessory { OwnedAccessoryBadge(id: entry.id) }
                                        }
                                        let count = entry.savedEquipmentID.flatMap { latestSaveProgress?.ownedEquipment[$0] }
                                        let caption = combined(entry.caption,
                                                               count.flatMap { $0.stored > 0 ? "库存 \($0.stored)" : nil } ?? "",
                                                               count.flatMap { $0.equipped > 0 ? "已装备 \($0.equipped)" : nil } ?? "")
                                        if !caption.isEmpty {
                                            Text(caption).font(CodexType.label).foregroundStyle(Palette.secondaryInk)
                                        }
                                    }
                                }
                                .wikiSidebarRow(selected: selected)
                            }.buttonStyle(.plain)
                                .accessibilityIdentifier("row-" + entry.id)
                        }
                        MoreRowsButton(count: results.count, limit: Binding(
                            get: { desks[current]?.listLimit ?? Desk.firstPageSize },
                            set: { if listCriteria(current) == criteria { desks[current, default: Desk()].listLimit = $0 } }
                        ), pageSize: Desk.firstPageSize)
                    }.padding(.horizontal, WikiPaneStyle.sidebarInset).padding(.bottom, 8).scrollTargetLayout()
                }
                .modifier(CatalogScrollAnchor(position: Binding(
                    get: { desks[current]?.listPosition },
                    set: {
                        if desks[current]?.listPosition != $0, listCriteria(current) == criteria {
                            desks[current, default: Desk()].listPosition = $0
                        }
                    }
                ), saveOnIdle: current == .weapon || current == .weaponTree))
                .scrollDismissesKeyboard(.interactively)
                .accessibilityIdentifier("wiki-catalog-list")
                .id(criteria)
            }
        }.padding(.top, WikiPaneStyle.sidebarInset).background(Palette.sidebar)
    }

    private func displayedRoute(_ catalog: Catalog, tab: Module) -> Route? {
        let desk = desks[tab] ?? Desk()
        let criteria = listCriteria(tab)
        if tab == .shop {
            let matches = catalog.results(tab, matching: criteria, progress: latestSave?.progress)
            if let route = desk.route, matches.contains(where: { $0.id == route.id }) { return route }
            return matches.first.map { Route(id: $0.id) }
        }
        if tab == .myEquipment {
            let routes = catalog.results(tab, matching: criteria, progress: latestSaveProgress).compactMap {
                catalog.visibleRoute(Route(id: $0.id))
            }
            if let route = desk.route, routes.contains(route) { return route }
            return routes.first
        }
        return retainedRoute(desk, criteria: criteria) ?? catalog.results(tab, matching: criteria)
            .first.flatMap { catalog.visibleRoute(Route(id: $0.id, weaponTree: tab == .weaponTree)) }
    }

    private func compactCatalogDetail(_ catalog: Catalog, tab: Module) -> some View {
        let rows = catalog.results(tab, matching: listCriteria(tab), progress: latestSaveProgress)
        var indexes: [String: Int] = [:]
        let ids = rows.enumerated().compactMap { index, row -> String? in
            guard let route = catalog.visibleRoute(Route(id: row.id, weaponTree: tab == .weaponTree)),
                  indexes[route.id] == nil else { return nil }
            indexes[route.id] = index
            return route.id
        }
        return detail(catalog, tab: tab).wikiOuterDetailNavigation(displayedRoute(catalog, tab: tab)?.id, in: ids) { id in
            guard let index = indexes[id] else { return }
            let route = Route(id: id, weaponTree: tab == .weaponTree)
            if tab == .monster { scroll.removeValue(forKey: route) }
            select(route, module: tab)
            let previousLimit = desks[tab, default: Desk()].listLimit
            desks[tab, default: Desk()].listLimit = max(previousLimit, index + 1)
            desks[tab, default: Desk()].listPosition = rows[index].id
            WikiHaptics.selection()
        }
    }

    private func retainedRoute(_ desk: Desk, criteria: Catalog.Criteria) -> Route? {
        guard let route = desk.route, criteria.activeGuildTasks?.contains(route.id) != false else { return nil }
        return route
    }

    @ViewBuilder private func filterLabel(_ filter: String, selected: Bool) -> some View {
        if filter == Catalog.limitedEquipmentFilter {
            Label {
                Text(filter)
            } icon: {
                Image(systemName: "diamond").foregroundStyle(selected ? Palette.onBlue : Palette.weaponArt)
            }
        } else if let mark = Catalog.MarkFilter(rawValue: filter) {
            HStack(spacing: 4) {
                Image(systemName: mark == .onceOnly ? "exclamationmark" : "diamond")
                    .foregroundStyle(selected ? Palette.onBlue : mark == .purple ? Palette.weaponArt : Palette.gold)
                    .accessibilityHidden(true)
                Text(mark.rawValue)
            }
        } else {
            Text(filter.isEmpty ? "全部" : filter)
        }
    }

    private func weaponColorMenu(selection: WeaponNameColor?) -> some View {
        WikiDropdown(title: "武器颜色") {
            HStack(spacing: 4) {
                if let selection {
                    Image(systemName: "circle.fill").foregroundStyle(Palette.weaponColor(selection))
                } else {
                    Image(systemName: "line.3.horizontal.decrease")
                }
                Text(selection?.title ?? "颜色")
            }
            .codexChip()
        } rows: { choose in
            WikiDropdownRow(title: "全部颜色", selected: selection == nil) {
                choose { updateList(.weapon) { $0.weaponColor = nil } }
            }
            ForEach(WeaponNameColor.allCases, id: \.self) { color in
                WikiDropdownRow(title: color.title, selected: selection == color) {
                    choose { updateList(.weapon) { $0.weaponColor = color } }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("武器颜色")
        .accessibilityValue(selection?.title ?? "全部颜色")
        .accessibilityIdentifier("weapon-color-filter")
    }

    private func dissectionSortMenu(_ selection: Catalog.DissectionSort) -> some View {
        WikiDropdown(title: "排序") {
            Label("排序", systemImage: "arrow.up.arrow.down").codexChip()
        } rows: { choose in
            ForEach(Catalog.DissectionSort.allCases, id: \.self) { sort in
                WikiDropdownRow(title: sort.rawValue, selected: selection == sort) {
                    choose { updateList(.monsterDissection) { $0.dissectionSort = sort } }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.rawValue)
        .accessibilityIdentifier("dissection-sort")
    }

    private func listCriteria(_ tab: Module) -> Catalog.Criteria {
        (desks[tab] ?? Desk()).criteria(favorites: bookmarks.monsterNames, activeGuildTasks: latestSave?.guildTasks?.inProgress)
    }

    private func updateList(_ tab: Module, _ change: (inout Desk) -> Void) {
        var desk = desks[tab] ?? Desk()
        let previous = listCriteria(tab)
        change(&desk)
        let next = desk.criteria(favorites: bookmarks.monsterNames, activeGuildTasks: latestSave?.guildTasks?.inProgress)
        if previous != next {
            if previous.filter != next.filter, let route = desk.route,
               catalog?.matchesQuickFilter(next.filter, module: tab, id: route.id) == false {
                desk.route = nil
            }
            if previous.filter != next.filter || previous.weaponColor != next.weaponColor ||
                previous.activeGuildTasks != next.activeGuildTasks || previous.dissectionSort != next.dissectionSort {
                WikiHaptics.selection()
            }
            desk.listPosition = nil
            desk.listLimit = Desk.firstPageSize
        }
        desks[tab] = desk
    }

    @ViewBuilder
    private func detail(_ catalog: Catalog, tab: Module) -> some View {
        if let route = displayedRoute(catalog, tab: tab), let entry = catalog.entry(for: route.id) {
            article(entry, route: route, catalog: catalog, open: navigate)
        } else {
            ContentUnavailableView("选择条目", systemImage: tab.icon)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func article(_ entry: Entry, route: Route, catalog: Catalog, open: @escaping (Route) -> Void,
                         openQuest: ((String) -> Void)? = nil, referencePreview: Bool = false) -> some View {
        Article(entry: entry, point: route.point, weaponTree: route.weaponTree, catalog: catalog,
                open: open, openQuest: openQuest ?? { id in
                    openWalkthrough(catalog, destination: .quest(id))
                }, position: referencePreview ? .constant(nil) : Binding(
                    get: { scroll[route] }, set: { if let value = $0 { scroll[route] = value } }
                ), state: referencePreview ? Binding(
                    get: { referenceArticleStates[route] ?? ArticleState() },
                    set: { referenceArticleStates[route] = $0 }
                ) : articleState(route),
                shopSearchTerm: entry.kind == "商店" && module == .shop && !referencePreview
                    ? Library.normalizedSearch(desks[.shop]?.query ?? "") : "",
                shopPurchasableOnly: entry.kind == "商店" && module == .shop && !referencePreview
                    && desks[.shop]?.filter == ShopDirectory.purchasableFilter)
            .id(route)
            .toolbar {
                if entry.supportsShopping { ShoppingShortcut() }
                if Module.forEntry(entry) == .material {
                    WikiTrailingToolbarItem {
                        ShoppingAddButton(items: [.init(id: entry.id, name: entry.name, quantity: 1)])
                    }
                } else if entry.kind == "怪物" {
                    WikiTrailingToolbarItem {
                        ShoppingAddButton(items: [catalog.monsterHunt(entry, progress: latestSave?.guildTasks)])
                    }
                }
                WikiTrailingToolbarItem(pinned: !entry.supportsShopping) {
                    WikiBookmarkButton(record: WikiBookmark(entry: entry, weaponTree: route.weaponTree), bookmarks: bookmarks)
                }
            }
    }

    private func articleState(_ route: Route) -> Binding<ArticleState> {
        Binding(get: { articleStates[route] ?? ArticleState() }, set: { articleStates[route] = $0 })
    }

    private func openWalkthrough(_ catalog: Catalog, destination: WikiBookmarkTarget) {
        WikiHaptics.selection()
        if walkthroughMaps == nil { walkthroughMaps = catalog.walkthroughMapLinks() }
        walkthroughBookmark = destination


    }

    private func openBookmark(_ record: WikiBookmark, catalog: Catalog) {
        switch record.id {
        case .article(let id, let weaponTree):
            let requested = Route(id: id, weaponTree: weaponTree)
            navigate(requested)
        case .stage, .quest:
            openWalkthrough(catalog, destination: record.id)
        }
    }

    private func favoritesPage(_ catalog: Catalog) -> some View {
        NavigationStack {
            Group {
                if bookmarks.records.isEmpty {
                    ContentUnavailableView("还没有收藏", systemImage: "heart")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(bookmarks.records) { record in
                                WikiBookmarkRow(record: record) { openBookmark(record, catalog: catalog) }
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: 840)
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle("全部收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回首页", systemImage: "chevron.backward") {
                        WikiHaptics.selection()
                        returnHome()
                    }
                }
            }
        }
    }

    private func select(_ route: Route, module target: Module) {
        searching = false
        if target == .guildTask, latestSave?.guildTasks?.inProgress.contains(route.id) != true {
            desks[target, default: Desk()].myGuildTasks = false
        }
        desks[target, default: Desk()].route = route
        desks[target, default: Desk()].presenting = true
    }

    private func openBattleEnemy(_ id: String) {
        // The home link carries the native configuration, even if the catalog
        // normally groups it under another entry with the same drops.
        openReference(Route(id: id), from: .page)
    }

    private func showAcquisitionNotice(_ batch: GameItemAcquisition) {
        let id = batch.id.uuidString
        guard id != (usesLANSaves ? lanAcquisitionSeen : localAcquisitionSeen) else { return }
        if usesLANSaves { lanAcquisitionSeen = id } else { localAcquisitionSeen = id }
        if acquisitionNotice == nil {
            acquisitionNotice = ItemAcquisitionNotice(batch: batch)
        } else {
            acquisitionNotice?.append(batch)
        }
    }

    private func openAcquiredItem(_ route: Route, from origin: ReferenceOrigin) {
        guard let notice = acquisitionNotice else { return }
        if notice.items.count == 1 {
            closeAcquisitionNotice()
        } else {
            acquisitionPinned = true
        }
        openReference(route, from: origin)
    }

    private func closeAcquisitionNotice() {
        acquisitionNotice = nil
        acquisitionPinned = false
    }

    private func navigate(_ route: Route) {
        guard let catalog, let route = catalog.visibleRoute(route), let entry = catalog.entry(for: route.id) else { return }
        guard !showsShopping, walkthroughBookmark == nil, case .module = currentCard,
              let target = route.weaponTree ? Module.weaponTree : Module.forEntry(entry) else {
            openReference(route, from: .page)
            return
        }
        if module == target, desk.route == route { return }
        WikiHaptics.selection()
        history.append(Visit(module: module, desk: desk))
        if target == .shop && module != .shop {
            desks[.shop, default: Desk()].query = ""
            desks[.shop, default: Desk()].filter = ""
        }
        if target == .monster && (module == .map || module == .material) {
            scroll[route] = "标题"
            articleStates[route]?.mapSelection = nil
        }
        select(route, module: target)
        show(.module(target))
    }

    private func back() {
        WikiHaptics.selection()
        searching = false
        if let visit = history.popLast() {
            show(.module(visit.module))
            desks[visit.module] = visit.desk
        } else { desks[module, default: Desk()].presenting = false }
    }

    private func returnHome() {
        WikiHaptics.selection()
        searching = false
        history.removeAll()
        clearOverlays()
        activeTab = .home
        homeDestination = nil
    }

    private var currentCard: HomeCard? {
        if case .shortcut(let card) = activeTab { return card }
        return homeDestination
    }

    private func show(_ card: HomeCard) {
        if case .module(let target) = card { module = target }
        if shortcutCards.contains(card) {
            homeDestination = nil
            activeTab = .shortcut(card)
        } else {
            activeTab = .home
            homeDestination = card
        }
    }

    private func openModule(_ selected: Module) {
        WikiHaptics.selection()
        if selected == .blueArt, desks[selected]?.route == nil {
            select(Route(id: Catalog.blueArtDataEntry.id), module: selected)
        }
        show(.module(selected))
    }
}

private struct ItemAcquisitionBanner: View {
    private let maximumRowsHeight: CGFloat = 190
    @State private var rowsHeight: CGFloat = 44

    let items: [GameItemAcquisition.Item]
    let catalog: Catalog
    let onOpen: (Route) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("最近获得", systemImage: "tray.and.arrow.down")
                    .font(CodexType.body.weight(.semibold))
                    .foregroundStyle(Palette.blue)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(action: onClose) {
                    Image(systemName: "xmark").font(CodexType.label.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭最近获得")
            }
            .padding(.leading, 14)
            Divider()
            ScrollView {
                rows
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        rowsHeight = min($0, maximumRowsHeight)
                    }
            }
            .frame(height: rowsHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxWidth: 420)
        .background(Palette.card, in: .rect(cornerRadius: 12))
        .clipShape(.rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Palette.outline, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                itemRow(item)
                if item.id != items.last?.id { Divider().padding(.leading, 14) }
            }
        }
    }

    @ViewBuilder private func itemRow(_ item: GameItemAcquisition.Item) -> some View {
        let route = catalog.visibleRoute(Route(id: item.entryID)) ?? Route(id: item.entryID)
        if let entry = catalog.entry(for: route.id) {
            Button { onOpen(route) } label: {
                row(entry.name, item: item, color: Palette.referenceAccent(item.entryID) ?? Palette.ink, linked: true)
            }
            .buttonStyle(.plain)
        } else {
            row("物品 \(item.id)", item: item, color: Palette.ink, linked: false)
        }
    }

    private func row(_ title: String, item: GameItemAcquisition.Item, color: Color, linked: Bool) -> some View {
        HStack(spacing: 10) {
            Text(title).font(CodexType.body).foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text("×\(item.quantity)").font(CodexType.label.monospacedDigit())
                .foregroundStyle(Palette.secondaryInk)
            if linked {
                Image(systemName: "chevron.right").font(CodexType.label)
                    .foregroundStyle(Palette.blue).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct WikiBookmarkRow: View {
    let record: WikiBookmark
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if case .article(let id, _) = record.id {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            ReferenceItemTitle(title: record.title, id: id).font(CodexType.body.weight(.semibold))
                            MaterialLimitBadge(item: id)
                            if id.hasPrefix("monster:") {
                                MonsterMarkBadges(marks: Catalog.monsterMarks(for: [id]))
                            }
                        }
                    } else {
                        Text(record.title).font(CodexType.body.weight(.semibold))
                    }
                    Text(record.category).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(Palette.blue)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(Palette.card, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private enum HomeCard: Identifiable, Hashable {
    case module(Module), ebook(EbookPage)
    case walkthrough, quests, favorites, shopping, teammateNeeds, skills, units, party, training, guildBooks, formationAcquisition, saveEditor

    var tabTitle: String {
        switch self {
        case .module(let module): module.rawValue
        case .ebook(let page): page.rawValue
        case .walkthrough: "图鉴使用指南"
        case .quests: "支线任务"
        case .favorites: "收藏"
        case .shopping: "素材清单"
        case .teammateNeeds: "队友需求"
        case .skills: "技能学习"
        case .party: "队伍编辑"
        case .units: "我的队友"
        case .training: "练级地点"
        case .guildBooks: "公会辞典与百科"
        case .formationAcquisition: "全阵型获取"
        case .saveEditor: "修改存档"
        }
    }

    var icon: String {
        switch self {
        case .module(let module): module.icon
        case .ebook(let page): page.icon
        case .walkthrough: "book.closed"
        case .quests: "list.number"
        case .favorites: "heart"
        case .shopping: "cart"
        case .teammateNeeds: "person.2"
        case .skills: "book.pages"
        case .party: "person.3.sequence"
        case .units: "person.text.rectangle"
        case .training: "figure.strengthtraining.traditional"
        case .guildBooks: "books.vertical"
        case .formationAcquisition: "square.grid.3x3"
        case .saveEditor: "slider.horizontal.3"
        }
    }

    var id: String {
        switch self {
        case .module(let module): "module." + module.rawValue
        case .ebook(let page): "ebook." + page.rawValue
        case .walkthrough: "walkthrough"
        case .quests: "quests"
        case .favorites: "favorites"
        case .shopping: "shopping"
        case .teammateNeeds: "teammateNeeds"
        case .skills: "skillLearning"
        case .party: "partyEditor"
        case .units: "myUnits"
        case .training: "training"
        case .guildBooks: "guildBooks"
        case .formationAcquisition: "formationAcquisition"
        case .saveEditor: "saveEditor"
        }
    }

    static let defaultOrder: [Self] = {
        let featured: [Module] = [.monster, .material]
        var leading = featured.map(Self.module) + [.training, .saveEditor]
        if WalkthroughContent.bundled != nil { leading += [.walkthrough, .quests] }
        let modules = Module.allCases.filter { !featured.contains($0) }.flatMap { module -> [Self] in
            switch module {
            case .guildTask: [.module(module), .guildBooks]
            case .formation: [.module(module), .formationAcquisition]
            default: [.module(module)]
            }
        }
        var extra: [Self] = []
        if let book = EbookReference.bundled {
            if !book.openings.isEmpty { extra.append(.ebook(.openings)) }
            if !book.digBonuses.isEmpty { extra.append(.ebook(.dig)) }
        }
        return leading + modules + extra + [.favorites, .shopping, .units, .party, .teammateNeeds, .skills]
    }()

    func columnsPerRow(_ columns: Int) -> Int {
        switch self {
        case .walkthrough: 1
        case .module(.monster), .module(.material), .module(.myEquipment), .favorites, .shopping, .teammateNeeds, .skills, .units, .party, .training, .saveEditor: min(columns, 2)
        default: columns
        }
    }
}

private struct ShortcutSettings: View {
    let cards: [HomeCard]
    let openLANSettings: () -> Void
    let save: ([HomeCard]) -> Void
    @State private var editMode = EditMode.inactive

    var body: some View {
        NavigationStack {
            List {
                Section("存档来源") {
                    Button(action: openLANSettings) {
                        Label("存档与战斗同步", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
                Section("标签栏显示") {
                    ForEach(cards) { card in
                        toggle(card)
                    }
                    .onMove { source, destination in
                        var order = cards
                        order.move(fromOffsets: source, toOffset: destination)
                        save(order)
                    }
                }

                let hidden = HomeCard.defaultOrder.filter { !cards.contains($0) }
                if !hidden.isEmpty {
                    Section("未显示") {
                        ForEach(hidden) { card in toggle(card) }
                    }
                }
            }
            .navigationTitle("我的")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(editMode.isEditing ? "完成" : "编辑") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                }
            }
            .environment(\.editMode, $editMode)
        }
    }

    private func toggle(_ card: HomeCard) -> some View {
        Toggle(isOn: Binding(get: { cards.contains(card) }, set: { enabled in
            var order = cards.filter { $0 != card }
            if enabled { order.append(card) }
            save(order)
        })) {
            Label(card.tabTitle, systemImage: card.icon)
        }
    }
}

private struct AccessoryTagLayout: Layout {
    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: min(width, view.sizeThatFits(.unspecified).width), height: nil))
            guard size != .zero else {
                origins.append(.zero)
                continue
            }
            if x > 0, x + size.width > width {
                y += lineHeight + 4
                x = 0
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            usedWidth = max(usedWidth, x + size.width)
            lineHeight = max(lineHeight, size.height)
            x += size.width + 6
        }
        return (CGSize(width: usedWidth, height: y + lineHeight), origins)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (view, origin) in zip(subviews, layout.origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                       anchor: .topLeading, proposal: ProposedViewSize(width: min(bounds.width, view.sizeThatFits(.unspecified).width), height: nil))
        }
    }
}

private struct CustomHomeCardWidth: LayoutValueKey {
    static let defaultValue = false
}

private struct HomeCardLayout: Layout {
    let width: CGFloat
    let spacing: CGFloat

    private func frames(for subviews: Subviews) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var rowStart = 0
        var rowCellWidth: CGFloat = 0
        var hasCustomWidth = false

        func finishRow() {
            for index in rowStart..<frames.count {
                frames[index].size.height = rowHeight
            }
        }

        for view in subviews {
            // Each reorderable card reports its own fixed width, including while it is dragged.
            let size = view.sizeThatFits(.unspecified)
            let custom = view[CustomHomeCardWidth.self]
            let needsSeparateRow = !hasCustomWidth && !custom && abs(size.width - rowCellWidth) > 0.001
            if x > 0 && (needsSeparateRow || x + size.width > width + 0.001) {
                finishRow()
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
                rowStart = frames.count
                hasCustomWidth = false
            }
            hasCustomWidth = hasCustomWidth || custom
            rowCellWidth = size.width
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        finishRow()
        return frames
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: width, height: frames(for: subviews).map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(for: subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

private struct WikiHome: View {
    private struct PopupMeasurement: Equatable {
        let rows: Int
        let height: CGFloat
    }

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var query = ""
    @State private var searchControlsFrame = CGRect.zero
    @State private var searchPopupFrame = CGRect.zero
    @State private var measuredPopup: PopupMeasurement?
    @State private var keepsSearchResults = false
    @FocusState private var searchFocused: Bool
    @AppStorage("wiki.homeSearchHistory") private var savedSearchHistory = Data()
    let catalog: Catalog
    let reading: HomeReadingPosition
    @State private var trackingScroll = false
    @State private var homeScroll = ScrollPosition()
    let open: (Module) -> Void
    let battle: GameBattleSnapshot?
    let openBattleEnemy: (String) -> Void
    let currentMap: String?
    let openWalkthrough: () -> Void
    let openQuests: () -> Void
    let openSideQuest: (String) -> Void
    let openEbook: (EbookPage) -> Void
    let recentBookmarks: [WikiBookmark]
    let openShopping: () -> Void
    let openTeammateNeeds: () -> Void
    let openTraining: () -> Void
    let openGuildBooks: () -> Void
    let openFormationAcquisition: () -> Void
    let openSaveEditor: () -> Void
    let openParty: () -> Void
    let openSkills: () -> Void
    let openUnits: () -> Void
    let openFavorites: () -> Void
    let openBookmark: (WikiBookmark) -> Void
    let openResult: (String, Module) -> Void

    private let spacing: CGFloat = 12
    @Environment(\.sideQuestProgress) private var sideQuestProgress
    @AppStorage("wiki.homeCardOrder.v1") private var savedCardOrder = Data()
    @AppStorage("wiki.homeCardSpans.v1") private var savedCardSpans = Data()
    @State private var editsCards = false
    private let searchHistoryLimit = 8
    private let homeCoordinateSpace = "wiki-home-content"

    private var searchHistory: [String] {
        (try? JSONDecoder().decode([String].self, from: savedSearchHistory)) ?? []
    }

    private var hasSearchTerm: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var showsSearchPopup: Bool {
        (searchFocused || keepsSearchResults) && (hasSearchTerm || !searchHistory.isEmpty)
    }

    var body: some View {
        GeometryReader { proxy in
            let margin: CGFloat = proxy.size.width >= 550 ? 24 : 16
            let width = max(0, min(880, proxy.size.width - margin * 2))
            let count = columnCount(for: width)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    brand
                    searchPanel
                    currentEnemiesSection
                    currentQuestSection
                    currentMapSection
                    VStack(alignment: .leading, spacing: spacing) {
                        HStack {
                            Text("图鉴分类")
                                .font(CodexType.title)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button(editsCards ? "完成" : "编辑卡片") { editsCards.toggle() }
                                .font(CodexType.body.weight(.semibold))
                                .frame(minHeight: 44)
                        }
                        homeCardGrid(width: width, columns: count)
                    }
                }
                .frame(width: width)
                .padding(.top, 12)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition($homeScroll)
            .onAppear { if reading.offset > 0 { homeScroll.scrollTo(y: reading.offset) } }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentOffset.y + geometry.contentInsets.top)
            } action: { _, offset in
                if trackingScroll { reading.offset = offset }
            }
            .onScrollPhaseChange { _, phase, context in
                if phase == .idle && trackingScroll {
                    reading.offset = max(0, context.geometry.contentOffset.y + context.geometry.contentInsets.top)
                }
                trackingScroll = phase == .interacting || phase == .decelerating
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .topLeading) {
                searchPopup(viewportHeight: proxy.size.height)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(SpatialTapGesture(coordinateSpace: .named(homeCoordinateSpace)).onEnded { tap in
                let insidePopup = showsSearchPopup && searchPopupFrame.contains(tap.location)
                if (searchFocused || keepsSearchResults), !searchControlsFrame.isEmpty,
                   !searchControlsFrame.contains(tap.location), !insidePopup {
                    searchFocused = false
                    keepsSearchResults = false
                }
            })
            .coordinateSpace(name: homeCoordinateSpace)
        }
    }

    private func columnCount(for width: CGFloat) -> Int {
        if textSize.isAccessibilitySize || width < 310 { return 1 }
        if width >= 640 { return 3 }
        return 2
    }

    private var brand: some View {
        Label {
            Text("遗迹图鉴 · 首页").font(CodexType.title)
        } icon: {
            Image(systemName: "book")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.onBlue)
                .frame(width: 32, height: 32)
                .background(Palette.blue, in: .rect(cornerRadius: 8))
        }
        .accessibilityAddTraits(.isHeader)
    }

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最后的神迹")
                .font(CodexType.display)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)

            searchControls
        }
        .padding(18)
        .background(Palette.adaptive(0x1F569D, 0x223D5E), in: .rect(cornerRadius: 14))
    }

    private var searchControls: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Palette.blue)
                .accessibilityHidden(true)
            TextField("搜索怪物、素材、装备、地图或任务", text: $query)
                .font(CodexType.body)
                .foregroundStyle(Palette.ink)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    rememberSearch(query)
                    keepsSearchResults = hasSearchTerm
                    searchFocused = false
                }
                .accessibilityLabel("全库搜索")
            if !query.isEmpty {
                Button {
                    query = ""
                    keepsSearchResults = false
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.secondaryInk)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, query.isEmpty ? 12 : 0)
        .frame(minHeight: 46)
        .background(Palette.card, in: .rect(cornerRadius: 8))
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(homeCoordinateSpace))
        } action: { frame in
            searchControlsFrame = frame
        }
    }

    @ViewBuilder private func searchPopup(viewportHeight: CGFloat) -> some View {
        let gap: CGFloat = 6
        let below = viewportHeight - searchControlsFrame.maxY - gap
        let above = searchControlsFrame.minY - gap
        let heightLimit = min(160, max(88, viewportHeight * 0.30))
        if showsSearchPopup, !searchControlsFrame.isEmpty,
           searchControlsFrame.maxY > 0, searchControlsFrame.minY < viewportHeight {
            let results = hasSearchTerm ? catalog.homeResults(matching: query) : []
            let rowCount = hasSearchTerm ? max(1, results.count) : searchHistory.count + 1
            let contentHeight = measuredPopup.flatMap { $0.rows == rowCount ? $0.height : nil }
                ?? CGFloat(rowCount * 44)
            let targetHeight = min(heightLimit, contentHeight)
            let opensAbove = below < targetHeight && above > below
            let height = min(targetHeight, opensAbove ? above : below)
            if height > 0 {
                ScrollView {
                    Group {
                        if hasSearchTerm { searchResults(results) }
                        else { searchHistoryMenu }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: PopupMeasurement.self) { geometry in
                        PopupMeasurement(rows: rowCount, height: geometry.size.height)
                    } action: { measurement in
                        measuredPopup = measurement
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .frame(width: searchControlsFrame.width, height: height)
                .background(Palette.card, in: .rect(cornerRadius: 8))
                .clipShape(.rect(cornerRadius: 8))
                .codexOutline()
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .contentShape(Rectangle())
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(homeCoordinateSpace))
                } action: { frame in
                    searchPopupFrame = frame
                }
                .offset(x: searchControlsFrame.minX,
                        y: opensAbove ? searchControlsFrame.minY - gap - height : searchControlsFrame.maxY + gap)
            }
        }
    }

    private func searchResults(_ results: [(module: Module, row: Catalog.Row)]) -> some View {
        VStack(spacing: 0) {
            if results.isEmpty {
                Text("未找到匹配条目")
                    .font(CodexType.body)
                    .foregroundStyle(Palette.secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .frame(minHeight: 44)
            } else {
                ForEach(results, id: \.row.id) { match in
                    if match.row.id != results.first?.row.id { Divider().padding(.horizontal, 12) }
                    Button {
                        rememberSearch(query)
                        searchFocused = false
                        openResult(match.row.id, match.module)
                    } label: {
                        HStack(spacing: 10) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                ReferenceItemTitle(title: match.row.name, id: match.row.id).font(CodexType.body)
                                if match.module == .monster {
                                    MonsterMarkBadges(marks: catalog.monsterMarks(named: match.row.name))
                                }
                                if match.module == .monsterDissection, let capture = catalog.dissection(match.row.id) {
                                    MonsterMarkBadges(marks: capture.marks)
                                }
                                if match.module == .material {
                                    MaterialLimitBadge(item: match.row.id)
                                    MaterialProgressBadge(item: match.row.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(match.module.rawValue).font(CodexType.label)
                        }
                        .foregroundStyle(Palette.blue)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 8))
    }

    private var searchHistoryMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("最近搜索")
                    .font(CodexType.body.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("清空") {
                    savedSearchHistory = Data()
                    WikiHaptics.selection()
                }
                .buttonStyle(.plain)
                .font(CodexType.small)
                .foregroundStyle(Palette.blue)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel("清空搜索历史")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            ForEach(searchHistory, id: \.self) { term in
                Divider().padding(.horizontal, 12)
                Button {
                    query = term
                    rememberSearch(term)
                    keepsSearchResults = true
                    searchFocused = false
                    WikiHaptics.selection()
                } label: {
                    Label(term, systemImage: "clock.arrow.circlepath")
                        .font(CodexType.body)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 8))
    }

    private func rememberSearch(_ query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Library.normalizedSearch(term)
        guard !key.isEmpty else { return }
        let previous = searchHistory.filter { Library.normalizedSearch($0) != key }
        if let data = try? JSONEncoder().encode(Array(([term] + previous).prefix(searchHistoryLimit))) {
            savedSearchHistory = data
        }
    }

    @ViewBuilder private var currentEnemiesSection: some View {
        if let battle {
            let enemies = catalog.battleEnemies(configurations: battle.configurations)
            if !enemies.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Label("当前敌人", systemImage: "target")
                        .font(CodexType.title)
                        .foregroundStyle(Palette.blue)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(enemies) { enemy in
                        let separateDrops = enemy.dropGroups.count > 1
                        VStack(alignment: .leading, spacing: 0) {
                            if separateDrops {
                                Text(enemy.name).font(CodexType.body)
                                    .accessibilityAddTraits(.isHeader)
                            }
                            ForEach(enemy.dropGroups) { group in
                                battleEnemyLink(name: enemy.name, group: group, showsName: !separateDrops)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.selection, in: .rect(cornerRadius: 12))
                .codexOutline(radius: 12)
            }
        }
    }

    private func battleEnemyLink(name: String, group: BattleEnemy.DropGroup, showsName: Bool) -> some View {
        let label = "配置 " + group.numbers.joined(separator: "、")
        return Button {
            openBattleEnemy(group.id)
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if showsName {
                        Text(name).font(CodexType.body)
                    }
                    Text(label).font(CodexType.label)
                        .foregroundStyle(Palette.secondaryInk)
                }
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").font(.footnote)
                    .foregroundStyle(Palette.blue)
                    .accessibilityHidden(true)
            }
            .padding(.leading, showsName ? 0 : 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name)，\(label)")
        .accessibilityIdentifier("home-battle-enemy-" + group.id)
    }

    @ViewBuilder private var currentQuestSection: some View {
        if let current = sideQuestProgress?.current, !current.isEmpty,
           let content = WalkthroughContent.bundled {
            VStack(alignment: .leading, spacing: 3) {
                Label("进行中的任务", systemImage: "clock.fill")
                    .font(CodexType.title)
                    .foregroundStyle(Palette.teal)
                    .accessibilityAddTraits(.isHeader)

                ForEach(content.quests.filter { current.contains($0.number) }.sorted { $0.number < $1.number }) { quest in
                    Button {
                        openSideQuest(quest.id)
                    } label: {
                        HStack(spacing: 8) {
                            Text(quest.title).font(CodexType.body)
                            Spacer(minLength: 6)
                            Image(systemName: "chevron.right")
                                .font(.footnote)
                                .foregroundStyle(Palette.teal)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home-current-quest-" + quest.id)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.tealWash, in: .rect(cornerRadius: 12))
            .codexOutline(radius: 12)
        }
    }

    @ViewBuilder private var currentMapSection: some View {
        if let currentMap {
            let maps = catalog.currentMapEntries(code: currentMap)
            if maps.region != nil || maps.submap != nil {
                VStack(alignment: .leading, spacing: 0) {
                    Label("当前地图", systemImage: "location.fill")
                        .font(CodexType.title)
                        .foregroundStyle(Palette.teal)
                        .accessibilityAddTraits(.isHeader)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 16) {
                            currentMapLinks(region: maps.region, submap: maps.submap)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 0) {
                            currentMapLinks(region: maps.region, submap: maps.submap)
                        }
                    }
                }
                .wikiDetailCard()
            }
        }
    }

    @ViewBuilder private func currentMapLinks(region: Entry?, submap: Entry?) -> some View {
        if let region { currentMapLink("大地图", entry: region) }
        if let submap { currentMapLink("子地图", entry: submap) }
    }

    private func currentMapLink(_ title: String, entry: Entry) -> some View {
        Button {
            openResult(entry.id, .map)
        } label: {
            HStack(spacing: 8) {
                Text(title).font(CodexType.small).foregroundStyle(Palette.secondaryInk)
                Text(entry.name).font(CodexType.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote).accessibilityHidden(true)
            }
            .foregroundStyle(Palette.blue)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("home-current-map-" + entry.id)
    }

    private var orderedCards: [HomeCard] {
        let defaults = HomeCard.defaultOrder
        guard let ids = try? JSONDecoder().decode([String].self, from: savedCardOrder) else { return defaults }
        var available = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, $0) })
        var saved = ids.compactMap { available.removeValue(forKey: $0) }
        let newlyAdded = !ids.contains("saveEditor")
        saved += defaults.filter { available[$0.id] != nil }
        if newlyAdded, let added = saved.firstIndex(of: .saveEditor) {
            let card = saved.remove(at: added)
            let insertAt = saved.firstIndex(of: .training).map { $0 + 1 } ?? 0
            saved.insert(card, at: insertAt)
        }
        return saved
    }

    private var cardSpans: [String: Int] {
        (try? JSONDecoder().decode([String: Int].self, from: savedCardSpans)) ?? [:]
    }

    @ViewBuilder
    private func homeCardGrid(width: CGFloat, columns: Int) -> some View {
        let spans = cardSpans
        if #available(iOS 27.0, *) {
            HomeCardLayout(width: width, spacing: spacing) {
                ForEach(orderedCards) { item in
                    sizedHomeCard(item, width: width, columns: columns, span: spans[item.id])
                }
                .reorderable()
            }
            .reorderContainer(for: HomeCard.self, move: moveCards)
        } else {
            let cards = orderedCards
            HomeCardLayout(width: width, spacing: spacing) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { index, item in
                    sizedHomeCard(item, width: width, columns: columns, span: spans[item.id])
                        .contextMenu {
                            Button("往前移", systemImage: "arrow.up") {
                                moveCard(at: index, by: -1)
                            }
                            .disabled(index == 0)
                            Button("往后移", systemImage: "arrow.down") {
                                moveCard(at: index, by: 1)
                            }
                            .disabled(index == cards.count - 1)
                        }
                }
            }
        }
    }

    private func sizedHomeCard(_ item: HomeCard, width: CGFloat, columns: Int, span: Int?) -> some View {
        let defaultWidth = (width + spacing) / CGFloat(item.columnsPerRow(columns)) - spacing
        let visibleSpan = span.map { min(columns, max(1, $0)) }
        let cardWidth = visibleSpan.map { (width + spacing) * CGFloat($0) / CGFloat(columns) - spacing } ?? defaultWidth
        return VStack(alignment: .leading, spacing: 4) {
            if editsCards {
                WikiDropdown(title: "卡片宽度") {
                    WikiDropdownLabel(value: visibleSpan.map { "\($0) 格" } ?? "默认宽度", icon: "rectangle.split.3x1")
               } rows: { choose in
                    WikiDropdownRow(title: "默认宽度", selected: span == nil) {
                        choose { saveCardSpan(nil, for: item) }
                    }
                    ForEach(1...max(columns, min(3, span ?? 1)), id: \.self) { option in
                        WikiDropdownRow(title: "\(option) 格", selected: span == option) {
                            choose { saveCardSpan(option, for: item) }
                        }
                        .disabled(option > columns)
                    }
                }
                .accessibilityLabel("\(item.tabTitle)卡片宽度")
                .accessibilityValue(visibleSpan.map { "\($0) 格" } ?? "默认宽度")
            }
            homeCard(item)
        }
        .frame(width: max(0, cardWidth), alignment: .leading)
        .layoutValue(key: CustomHomeCardWidth.self, value: span != nil)
    }

    private func saveCardSpan(_ span: Int?, for card: HomeCard) {
        var spans = cardSpans
        spans[card.id] = span
        guard let data = try? JSONEncoder().encode(spans) else { return }
        savedCardSpans = data
        WikiHaptics.selection()
    }

    private func moveCard(at index: Int, by offset: Int) {
        var order = orderedCards.map(\.id)
        let destination = index + offset
        guard order.indices.contains(index), order.indices.contains(destination) else { return }
        order.swapAt(index, destination)
        saveCardOrder(order)
    }

    @available(iOS 27.0, *)
    private func moveCards(_ difference: ReorderDifference<String, ReorderableSingleCollectionIdentifier>) {
        let original = orderedCards.map(\.id)
        let moving = Set(difference.sources)
        var order = original.filter { !moving.contains($0) }
        let insertion: Int
        switch difference.destination.position {
        case .before(let id):
            guard let index = order.firstIndex(of: id) else { return }
            insertion = index
        case .end:
            insertion = order.endIndex
        }
        order.insert(contentsOf: difference.sources, at: insertion)
        guard order != original else { return }
        saveCardOrder(order)
    }

    private func saveCardOrder(_ order: [String]) {
        guard let data = try? JSONEncoder().encode(order) else { return }
        savedCardOrder = data
    }

    @ViewBuilder private func homeCard(_ item: HomeCard) -> some View {
        switch item {
        case .module(let module):
            card(module, featured: module == .monster || module == .material || module == .myEquipment)
        case .ebook(let page):
            ebookCard(page)
        case .quests:
            entryCard(item.tabTitle, description: "按编号查接取地点、委托人与奖励", icon: item.icon,
                      accent: Palette.gold, wash: Palette.goldWash, featured: false, action: openQuests)
        case .walkthrough:
            walkthroughCard
        case .favorites:
            favoritesSection
        case .shopping:
            entryCard("素材清单", description: "待取得素材与刷取路线", icon: "cart",
                      accent: Palette.teal, wash: Palette.tealWash, featured: true, action: openShopping)
        case .skills:
            entryCard(item.tabTitle, description: "查看队员的招式、派生和学习进度", icon: item.icon,
                      accent: Palette.blue, wash: Palette.selection, featured: true, action: openSkills)
        case .party:
            entryCard(item.tabTitle, description: "调整队员、站位与阵型，保存编队方案", icon: item.icon,
                      accent: Palette.blue, wash: Palette.selection, featured: true, action: openParty)
        case .units:
            entryCard(item.tabTitle, description: "查看阵容、属性、装备和升级缺口", icon: item.icon,
                      accent: Palette.blue, wash: Palette.selection, featured: true, action: openUnits)
        case .teammateNeeds:
            entryCard("队友需求", description: "从游戏存档查看队友缺哪些道具", icon: "person.2",
                      accent: Palette.teal, wash: Palette.tealWash, featured: true, action: openTeammateNeeds)
        case .training:
            entryCard(item.tabTitle, description: "按存档 BR 和单场敌人数查找刷新点", icon: item.icon,
                      accent: Palette.teal, wash: Palette.tealWash, featured: true, action: openTraining)
        case .guildBooks:
            entryCard(item.tabTitle, description: "等级凭证、主线条件与任务顺序", icon: item.icon,
                      accent: Palette.gold, wash: Palette.goldWash, featured: false, action: openGuildBooks)
        case .formationAcquisition:
            entryCard(item.tabTitle, description: "用存档核对收集进度与阵型解锁顺序", icon: item.icon,
                      accent: Palette.gold, wash: Palette.goldWash, featured: false, action: openFormationAcquisition)
        case .saveEditor:
            entryCard(item.tabTitle, description: "修改所选游戏存档的战斗等级 BR", icon: item.icon,
                      accent: Palette.blue, wash: Palette.selection, featured: false, action: openSaveEditor)
        }
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            entryCard("收藏", description: "查看全部收藏", icon: "heart",
                      accent: Palette.blue, wash: Palette.selection, featured: true,
                      showsBorder: false, action: openFavorites)

            if !recentBookmarks.isEmpty {
                ForEach(recentBookmarks) { record in
                    Divider().padding(.horizontal, 14)
                    WikiBookmarkRow(record: record) { openBookmark(record) }
                        .padding(.horizontal, 2)
                }
            }
        }
        .background(Palette.card)
        .clipShape(.rect(cornerRadius: 12))
        .codexOutline(radius: 12)
    }

    private func ebookCard(_ page: EbookPage) -> some View {
        let (description, accent, wash): (String, Color, Color) = switch page {
        case .openings: ("开放时机与返回路线", Palette.teal, Palette.tealWash)
        case .dig: ("增加采集上限的地点", Palette.teal, Palette.tealWash)
        }

        return entryCard(page.rawValue, description: description, icon: page.icon,
                         accent: accent, wash: wash, featured: false) {
            openEbook(page)
        }
    }

    private var walkthroughCard: some View {
        Button(action: openWalkthrough) {
            HStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.gold)
                    .frame(width: 38, height: 38)
                    .background(Palette.goldWash, in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text("图鉴使用指南").font(CodexType.title)
                    Text("查询方法、游戏联动与存档备份")
                        .font(CodexType.small)
                        .foregroundStyle(Palette.secondaryInk)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.blue)
                    .accessibilityHidden(true)
            }
            .padding(14)
        }
        .buttonStyle(HomeCardStyle())
    }

    private func card(_ module: Module, featured: Bool) -> some View {
        let (title, description, accent, wash): (String, String, Color, Color) = switch module {
        case .monster: ("怪物图鉴", "刷新地点、掉落与分解素材", Palette.blue, Palette.selection)
        case .monsterDissection: ("怪物分解", "捕获来源、分解产物与出售交易度", Palette.teal, Palette.tealWash)
        case .material: ("素材反查", "来源怪物、地图采集与挖掘", Palette.teal, Palette.tealWash)
        case .weapon: ("武器图鉴", "武器属性、效果与武器技", Palette.blue, Palette.selection)
        case .weaponTree: ("武器派生", "强化分支与所需素材", Palette.blue, Palette.selection)
        case .accessory: ("饰品图鉴", "属性加成与装备效果", Palette.gold, Palette.goldWash)
        case .shop: ("商店", "按城市找店、按商品反查", Palette.teal, Palette.tealWash)
        case .myEquipment: ("我的装备", "查看存档里的武器、饰品与盾牌", Palette.blue, Palette.selection)
        case .map: ("地图与采集", "怪物、采集点与宝箱", Palette.teal, Palette.tealWash)
        case .guildTask: ("公会任务", "任务目标与奖励", Palette.gold, Palette.goldWash)
        case .formation: ("阵型图鉴", "站位、属性倍率与升阶条件", Palette.blue, Palette.selection)
        case .arcana: ("禁咒", "队长、队员与法术搭配", Palette.gold, Palette.goldWash)
        case .blueArt: ("青天技", "习得数据、专有技、召唤与武器技", Palette.blue, Palette.selection)
        case .character: ("42人介绍", "招募、技能与培养建议", Palette.gold, Palette.goldWash)
        case .career: ("职业属性", "各档加成与转职条件", Palette.blue, Palette.selection)
        }

        return entryCard(title, description: description, icon: module.icon,
                         accent: accent, wash: wash, featured: featured) {
            open(module)
        }
    }

    private func entryCard(_ title: String, description: String, icon: String,
                           accent: Color, wash: Color, featured: Bool,
                           showsBorder: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 38, height: 38)
                    .background(wash, in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(CodexType.title)
                    Text(description)
                        .font(CodexType.small)
                        .foregroundStyle(Palette.secondaryInk)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.blue)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: featured ? 150 : 140, alignment: .topLeading)
        }
        .buttonStyle(HomeCardStyle(showsBorder: showsBorder))
        .accessibilityLabel(title)
        .accessibilityHint(description)
    }

    private struct HomeCardStyle: ButtonStyle {
        var showsBorder = true

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 12)
            configuration.label
                .background(configuration.isPressed ? Palette.selection : Palette.card, in: shape)
                .overlay {
                    if showsBorder { shape.strokeBorder(Palette.outline).allowsHitTesting(false) }
                }
                .contentShape(.interaction, Rectangle())
        }
    }
}

private struct CatalogScrollAnchor: ViewModifier {
    @Binding var position: String?
    let saveOnIdle: Bool
    @State private var visibleID: String?

    func body(content: Content) -> some View {
        if saveOnIdle {
            content
                .scrollPosition(id: $visibleID)
                .onAppear { visibleID = position }
                .onChange(of: position) { _, restored in visibleID = restored }
                .onScrollPhaseChange { _, phase in
                    if phase == .idle, let visibleID { position = visibleID }
                }
        } else {
            content.scrollPosition(id: $position)
        }
    }
}

extension GeometryProxy {
    var wikiActiveFoldFrame: CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return reservedRegions(kind: .division, options: [], layoutDirectionBehavior: .fixed)
            .first(where: \.isActive)?.frame.intersection(CGRect(origin: .zero, size: size))
    }
}

/// Observe the size class inside the system navigation and tab containers.
struct WorkspaceLayout<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ViewBuilder let content: (GeometryProxy, Bool) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(proxy, sizeClass == .regular)
        }
    }
}
