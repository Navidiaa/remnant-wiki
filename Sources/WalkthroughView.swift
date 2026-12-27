import SwiftUI

extension EnvironmentValues {
    @Entry var sideQuestProgress: SideQuestSave.Progress? = nil
    @Entry var chooseSideQuestSaveFolder: (() -> Void)? = nil
}

@Observable
@MainActor
private final class WalkthroughProgress {
    static let shared = WalkthroughProgress(cards: WalkthroughContent.bundled?.cards ?? [])
    private let defaults = UserDefaults.standard
    private static let paragraphKey = "walkthrough.completedCards"
    private static let legacyParagraphKey = "walkthrough.completedParagraphs"

    private(set) var paragraphs: Set<String>

    init(cards: [WalkthroughContent.Card]) {
        if let saved = defaults.stringArray(forKey: Self.paragraphKey) {
            paragraphs = Set(saved)
        } else {
            let legacy = Set(defaults.stringArray(forKey: Self.legacyParagraphKey) ?? [])
            paragraphs = Set(cards.filter { card in
                legacy.contains(card.id) || (!card.steps.isEmpty && card.steps.allSatisfy { legacy.contains($0.id) })
            }.map(\.id))
        }
    }

    func saveMigration() {
        if defaults.object(forKey: Self.paragraphKey) == nil {
            defaults.set(paragraphs.sorted(), forKey: Self.paragraphKey)
        }
    }

    func toggleParagraph(_ id: String) {
        if !paragraphs.insert(id).inserted { paragraphs.remove(id) }
        defaults.set(paragraphs.sorted(), forKey: Self.paragraphKey)
        WikiHaptics.selection()
    }
}

struct WalkthroughView<ArticleContent: View>: View {
    private enum Page: Hashable {
        case quests
        case quest(String)
        case article(Route)
    }

    private struct ReadingPosition: Codable, Equatable {
        static var key: String { "walkthrough.readingPosition" }
        let stageID: String
        let selectedID: String
        let visibleID: String
    }

    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.self) private var environment
    @Environment(\.sideQuestProgress) private var sideQuestProgress
    @Environment(\.latestMaterialInventory) private var latestMaterialInventory
    private var hasVerticalToolbar: Bool {
        guard #available(iOS 27.1, *) else { return false }
        return environment.toolbarVerticalEdge != nil
    }

    private let progress = WalkthroughProgress.shared
    @State private var path: [Page] = []
    @State private var paneQuestPath: [String] = []
    @State private var stageID: String?
    @State private var selectedID: String?
    @State private var paragraphPositions: [String: String] = [:]
    @State private var questPositions: [String: String] = [:]

    let directory: Bool
    let initialQuest: String?
    let content: WalkthroughContent
    let maps: WalkthroughMapLinks
    let bookmarks: WikiBookmarks
    let close: () -> Void
    @ViewBuilder let article: (Route, @escaping (Route) -> Void, @escaping (String) -> Void) -> ArticleContent
    private let cards: [String: WalkthroughContent.Card]
    private let quests: [String: WalkthroughContent.Quest]
    private let orderedStages: [WalkthroughContent.Stage]
    private let paragraphs: [String: [WalkthroughContent.Stage.Paragraph]]

    init(content: WalkthroughContent, maps: WalkthroughMapLinks, bookmarks: WikiBookmarks,
         directory: Bool = false, destination: WikiBookmarkTarget?, close: @escaping () -> Void,
         @ViewBuilder article: @escaping (Route, @escaping (Route) -> Void, @escaping (String) -> Void) -> ArticleContent) {
        self.directory = directory
        if case .quest(let id) = destination { initialQuest = id } else { initialQuest = nil }
        self.content = content
        self.maps = maps
        self.bookmarks = bookmarks
        self.close = close
        self.article = article
        let cards = Dictionary(content.cards.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.cards = cards
        quests = Dictionary(content.quests.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let stages = Dictionary(content.stages.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        orderedStages = content.chapters.flatMap(\.stageIds).compactMap { stages[$0] }
        let entriesByStage = stages.mapValues { $0.paragraphs(cards: cards) }
        paragraphs = entriesByStage
        if let data = UserDefaults.standard.data(forKey: ReadingPosition.key),
           let saved = try? JSONDecoder().decode(ReadingPosition.self, from: data),
           let entries = entriesByStage[saved.stageID], let first = entries.first {
            let validIDs = Set(entries.map(\.id))
            let selected = validIDs.contains(saved.selectedID) ? saved.selectedID : first.id
            _stageID = State(initialValue: saved.stageID)
            _selectedID = State(initialValue: selected)
            _paragraphPositions = State(initialValue: [
                saved.stageID: validIDs.contains(saved.visibleID) ? saved.visibleID : selected
            ])
        }
        switch destination {
        case .stage(let id) where stages[id] != nil:
            _stageID = State(initialValue: id)
            _selectedID = State(initialValue: nil)
            _paragraphPositions = State(initialValue: [:])
        case .quest(let id) where !directory && quests[id] != nil:
            _path = State(initialValue: [.quest(id)])
        default: break
        }
    }

    private var stage: WalkthroughContent.Stage? {
        orderedStages.first { $0.id == stageID } ?? orderedStages.first
    }

    private var readingPosition: ReadingPosition? {
        guard let stage, let entries = paragraphs[stage.id], let first = entries.first else { return nil }
        let selected = entries.first { $0.id == selectedID }?.id ?? first.id
        return ReadingPosition(stageID: stage.id, selectedID: selected,
                               visibleID: paragraphPositions[stage.id] ?? selected)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if directory {
                    questBrowser(initial: initialQuest)
                } else if let stage {
                    reader(stage)
                } else {
                    ContentUnavailableView("攻略资料无法载入", systemImage: "book.closed")
                }
            }
            .navigationTitle(directory ? "支线任务" : "图鉴使用指南")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !directory, let record = currentBookmark {
                    WikiTrailingToolbarItem(pinned: true) {
                        WikiBookmarkButton(record: record, bookmarks: bookmarks)
                    }
                }
                if hasVerticalToolbar, paneQuest != nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("返回支线列表", systemImage: "chevron.backward", action: returnToQuestList)
                    }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button(directory || initialQuest != nil ? "返回" : "首页", systemImage: directory || initialQuest != nil ? "chevron.backward" : "house") {
                        WikiHaptics.selection()
                        if !directory { saveReadingPosition(readingPosition) }
                        close()
                    }
                }
                if !directory {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("全部支线", systemImage: "list.bullet") {
                            WikiHaptics.selection()
                            path.append(.quests)
                        }
                    }
                }
            }
            .navigationDestination(for: Page.self) { page in
                switch page {
                case .quests:
                    questBrowser(initial: nil)
                case .quest(let id):
                    questBrowser(initial: id)
                case .article(let route):
                    article(route, openArticle, openQuest)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .task { progress.saveMigration() }
        .onChange(of: readingPosition) { _, position in if !directory { saveReadingPosition(position) } }
        .environment(\.openURL, OpenURLAction { url in
            if let id = QuestReferences.id(for: url) { openQuest(id); return .handled }
            guard let route = maps.route(for: url) else { return .discarded }
            openArticle(route)
            return .handled
        })
    }

    private var currentBookmark: WikiBookmark? {
        if let paneQuest { return questBookmark(paneQuest) }
        return stage.map { WikiBookmark(id: .stage($0.id), title: $0.title, category: "使用指南") }
    }

    private func questBookmark(_ quest: WalkthroughContent.Quest) -> WikiBookmark {
        WikiBookmark(id: .quest(quest.id), title: quest.title, category: "支线任务")
    }

    private func saveReadingPosition(_ position: ReadingPosition?) {
        guard let position, let data = try? JSONEncoder().encode(position) else { return }
        UserDefaults.standard.set(data, forKey: ReadingPosition.key)
    }

    private func reader(_ stage: WalkthroughContent.Stage) -> some View {
        let entries = paragraphs[stage.id, default: []]
        let selected = entries.first { $0.id == selectedID } ?? entries.first
        let associated = (selected?.questIDs ?? []).compactMap { quests[$0] }
        let hasQuestPanel = !associated.isEmpty || !paneQuestPath.isEmpty
        return GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size)
            let fold = proxy.wikiActiveFoldFrame
            let gap = fold.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }

            if let gap, gap.height > gap.width {
                let split = gap.minX >= 240 && bounds.width - gap.maxX >= 220 && !textSize.isAccessibilitySize
                if split {
                    HStack(spacing: 0) {
                        mainColumn(stage, entries: entries, selected: selected?.id)
                            .frame(width: gap.minX)
                        Color.clear.frame(width: gap.width).accessibilityHidden(true)
                        if hasQuestPanel {
                            questColumn(associated, paragraphID: selected?.id)
                                .frame(width: bounds.width - gap.maxX)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let useLeft = gap.minX >= bounds.width - gap.maxX
                    mainColumn(stage, entries: entries, selected: selected?.id, inlineQuests: associated)
                        .frame(width: useLeft ? gap.minX : bounds.width - gap.maxX)
                        .frame(maxWidth: .infinity, alignment: useLeft ? .leading : .trailing)
                }
            } else if let gap {
                let useTop = gap.minY >= bounds.height - gap.maxY
                mainColumn(stage, entries: entries, selected: selected?.id, inlineQuests: associated)
                    .frame(height: useTop ? gap.minY : bounds.height - gap.maxY)
                    .frame(maxHeight: .infinity, alignment: useTop ? .top : .bottom)
            } else if bounds.width >= 610 && !textSize.isAccessibilitySize {
                HStack(spacing: 0) {
                    mainColumn(stage, entries: entries, selected: selected?.id)
                        .frame(width: hasQuestPanel ? bounds.width * 0.60 : bounds.width)
                    if hasQuestPanel {
                        Divider()
                        questColumn(associated, paragraphID: selected?.id)
                    }
                }
            } else {
                mainColumn(stage, entries: entries, selected: selected?.id, inlineQuests: associated)
            }
        }
        .background(Palette.paper)
        .wikiOuterDetailNavigation(paneQuestPath.count == 1 ? paneQuest?.id : nil, in: associated.map(\.id)) { id in
            paneQuestPath = [id]
            WikiHaptics.selection()
        }
        .wikiOuterDetailNavigation(paneQuest == nil ? stage.id : nil, in: orderedStages.map(\.id)) { id in
            if let destination = orderedStages.first(where: { $0.id == id }) { switchStage(to: destination) }
        }
    }

    private func mainColumn(_ stage: WalkthroughContent.Stage, entries: [WalkthroughContent.Stage.Paragraph],
                            selected: String?, inlineQuests: [WalkthroughContent.Quest]? = nil) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            stageHeader(stage, entries: entries)
                .padding(WikiPaneStyle.sidebarInset)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: WikiPaneStyle.sidebarSpacing) {
                        ForEach(entries) { entry in
                            paragraph(entry, selected: selected == entry.id, inlineQuests: inlineQuests)
                        }
                        stageFooter(stage)
                    }
                    .scrollTargetLayout()
                    .padding(WikiPaneStyle.sidebarInset)
                    .frame(maxWidth: 880)
                    .frame(maxWidth: .infinity)
                }
                .scrollPosition(id: position(key: stage.id, in: $paragraphPositions), anchor: .top)
                .id(stage.id)
                .onChange(of: paneQuestPath.last) { _, questID in
                    if inlineQuests != nil, questID != nil { proxy.scrollTo("inline-quest-panel", anchor: .top) }
                }
            }
        }
        .background(Palette.sidebar)
    }

    private func stageHeader(_ stage: WalkthroughContent.Stage,
                             entries: [WalkthroughContent.Stage.Paragraph]) -> some View {
        let cardIDs = entries.compactMap(\.card?.id)
        let tasks = entries.flatMap(\.questIDs)
        return VStack(alignment: .leading, spacing: 5) {
            WikiDropdown(title: "切换阶段") {
                WikiDropdownLabel(value: stage.title, icon: "list.bullet.rectangle")
            } rows: { select in
                ForEach(orderedStages) { choice in
                    WikiDropdownRow(title: choice.title, selected: stage.id == choice.id) {
                        select { switchStage(to: choice) }
                    }
                }
            }
            .accessibilityLabel("切换阶段")
            .accessibilityValue(stage.title)

            let completed = sideQuestProgress.map { progress in
                tasks.count { id in quests[id].map { progress.completed.contains($0.number) } == true }
            }
            Text("段落 \(cardIDs.filter { progress.paragraphs.contains($0) }.count)/\(cardIDs.count) · 支线 \(completed.map(String.init) ?? "—")/\(tasks.count)")
                .font(CodexType.small)
                .foregroundStyle(Palette.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func stageFooter(_ stage: WalkthroughContent.Stage) -> some View {
        if let index = orderedStages.firstIndex(where: { $0.id == stage.id }) {
            let previous = index > 0 ? orderedStages[index - 1] : nil
            let next = index + 1 < orderedStages.count ? orderedStages[index + 1] : nil
            HStack(spacing: 12) {
                stageButton("上一部分", icon: "chevron.left", destination: previous)
                stageButton("下一部分", icon: "chevron.right", destination: next)
            }
            .padding(.top, 6)
        }
    }

    private func stageButton(_ title: String, icon: String, destination: WalkthroughContent.Stage?) -> some View {
        Button {
            if let destination { switchStage(to: destination) }
        } label: {
            Label(title, systemImage: icon)
                .font(CodexType.body)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(destination == nil)
        .accessibilityHint(destination?.title ?? "")
    }

    private func switchStage(to destination: WalkthroughContent.Stage) {
        guard stage?.id != destination.id else { return }
        WikiHaptics.selection()
        stageID = destination.id
        selectedID = nil
        paneQuestPath.removeAll()
        paragraphPositions[destination.id] = nil
    }

    private func paragraph(_ entry: WalkthroughContent.Stage.Paragraph, selected: Bool,
                           inlineQuests: [WalkthroughContent.Quest]?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    if !selected {
                        WikiHaptics.selection()
                        paneQuestPath.removeAll()
                    }
                    selectedID = entry.id
                } label: {
                    HStack(spacing: 10) {
                        Text(entry.card?.title ?? "阶段开头")
                            .font(CodexType.body.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !entry.questIDs.isEmpty {
                            Text("\(entry.questIDs.count) 个支线")
                                .font(CodexType.label)
                                .foregroundStyle(Palette.secondaryInk)
                        }
                        Image(systemName: selected ? "chevron.down" : "chevron.right")
                            .font(.footnote)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .padding(6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isHeader, .isSelected] : .isHeader)
                if let card = entry.card { paragraphCompletion(card) }
            }
            if selected {
                if let card = entry.card {
                    Divider()
                    cardBody(card)
                        .padding(12)
                }
                if let inlineQuests, !inlineQuests.isEmpty || !paneQuestPath.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        if let quest = paneQuest {
                            if !hasVerticalToolbar || paneQuestPath.count > 1 { paneBackButton }
                            questDetailBody(quest, openDependency: openPaneQuest)
                        } else {
                            questRows(inlineQuests)
                        }
                    }
                    .padding(12)
                    .id("inline-quest-panel")
                }
            }
        }
        .wikiSidebarCard(selected: selected)
    }

    private func cardBody(_ card: WalkthroughContent.Card) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !card.summary.isEmpty { linkedText(card.summary) }
            steps(card.steps)
            textSection("备注", card.notes)
            assets(card.assetIds)
            ebookPhotos(for: card.id)
            let related = card.relatedQuestIds.compactMap { quests[$0] }
            if !related.isEmpty {
                DisclosureGroup("相关支线") {
                    ForEach(related) { quest in
                        Button(quest.title) { openPaneQuest(quest.id) }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                .font(CodexType.body)
            }
        }
    }

    private func questColumn(_ quests: [WalkthroughContent.Quest], paragraphID: String?) -> some View {
        Group {
            if let quest = paneQuest {
                VStack(alignment: .leading, spacing: 0) {
                    if !hasVerticalToolbar || paneQuestPath.count > 1 {
                        HStack(spacing: 8) {
                            if paneQuestPath.count > 1 { paneBackButton }
                            Spacer(minLength: 0)
                            if !hasVerticalToolbar {
                                Button(action: returnToQuestList) {
                                    Label("返回支线列表", systemImage: "list.bullet")
                                        .font(CodexType.body)
                                        .frame(minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(Palette.blue)
                            }
                        }
                        .padding(.horizontal, WikiPaneStyle.detailInset)
                        Divider()
                    }
                    ScrollView {
                        questDetailBody(quest, openDependency: openPaneQuest)
                            .wikiDetailCard()
                            .padding(WikiPaneStyle.detailInset)
                    }
                    .id(quest.id)
                }
            } else {
                ScrollView {
                    questRows(quests)
                        .wikiDetailCard()
                        .padding(WikiPaneStyle.detailInset)
                }
                .scrollPosition(id: position(key: paragraphID ?? "", in: $questPositions), anchor: .top)
                .id(paragraphID)
            }
        }
        .background(Palette.paper)
    }

    private var paneQuest: WalkthroughContent.Quest? {
        paneQuestPath.last.flatMap { quests[$0] }
    }

    private func returnToQuestList() {
        WikiHaptics.selection()
        paneQuestPath.removeAll()
    }

    private var paneBackButton: some View {
        Button {
            WikiHaptics.selection()
            _ = paneQuestPath.popLast()
        } label: {
            Label(paneQuestPath.count > 1 ? "返回上一任务" : "返回支线列表", systemImage: "chevron.backward")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.blue)
    }

    private func questRows(_ quests: [WalkthroughContent.Quest]) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            Text("支线任务").font(CodexType.title).accessibilityAddTraits(.isHeader)
            ForEach(quests) { quest in
                WalkthroughQuestRow(quest: quest, open: openPaneQuest)
            }
        }
        .scrollTargetLayout()
    }

    private func questBrowser(initial: String?) -> some View {
        QuestDirectory(quests: content.quests.sorted { $0.number < $1.number }, initial: initial) { quest, select in
            ScrollView {
                questDetailBody(quest, openDependency: select)
                    .wikiDetailCard()
                    .padding(WikiPaneStyle.detailInset)
                    .frame(maxWidth: 760, alignment: .leading)
            }
            .id(quest.id)
            .toolbar {
                WikiTrailingToolbarItem(pinned: true) {
                    WikiBookmarkButton(record: questBookmark(quest), bookmarks: bookmarks)
                }
            }
            .environment(\.openURL, OpenURLAction { url in
                if let id = QuestReferences.id(for: url) { select(id); return .handled }
                if let route = maps.route(for: url) { openArticle(route); return .handled }
                return .discarded
            })
        }
    }

    private func questDetailBody(_ quest: WalkthroughContent.Quest, openDependency: @escaping (String) -> Void) -> some View {
        let location = [quest.acceptance.city, quest.acceptance.place].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let rewards = quest.rewardsSummary.isEmpty
            ? ([quest.goldReward.map { "\($0)G" }].compactMap { $0 } + quest.itemRewards.map(rewardDisplay))
            : [rewardSummary(quest.rewardsSummary, items: quest.itemRewards)]
        return VStack(alignment: .leading, spacing: 16) {
            Text(quest.title).font(CodexType.display).accessibilityAddTraits(.isHeader)
            SideQuestCompletionMark(quest: quest, showsLabel: true)

            textSection("接取", [location, quest.acceptance.npc].compactMap { $0 })
            textSection("前置条件", quest.conditions)
            ForEach(quest.dependencyIds.compactMap { quests[$0] }) { dependency in
                Button(dependency.title) { openDependency(dependency.id) }
                    .frame(minHeight: 44)
            }
            textSection("接取与完成时机", quest.timingNotes.map(\.text))
            if !quest.steps.isEmpty {
                sectionTitle("步骤")
                steps(quest.steps)
            }
            ForEach(quest.decisionSequences.indices, id: \.self) { index in
                let sequence = quest.decisionSequences[index]
                textSection(sequence.title, [sequence.entries.joined(separator: " → ")])
            }
            textSection("路线", quest.routeSequence)
            textSection("奖励", rewards)
            textSection("解锁", quest.unlocks)
            if !quest.additionalRewards.isEmpty {
                sectionTitle("追加奖励")
                ForEach(quest.additionalRewards.indices, id: \.self) { index in
                    let reward = quest.additionalRewards[index]
                    let gains = ([reward.gold.map { "\($0)G" }].compactMap { $0 } + reward.items.map(rewardDisplay))
                    linkedText([reward.condition, gains.joined(separator: "、")].filter { !$0.isEmpty }.joined(separator: " "))
                }
            }
            textSection("费用", quest.costs.map { "\($0.item) · \($0.gold)G" })
            textSection("备注", quest.notes)
            assets(quest.assetIds)
            ebookPhotos(for: quest.id)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func steps(_ steps: [WalkthroughContent.Step]) -> some View {
        ForEach(steps.sorted { $0.order < $1.order }) { step in
            linkedText(step.text)
        }
    }

    private func paragraphCompletion(_ card: WalkthroughContent.Card) -> some View {
        let checked = progress.paragraphs.contains(card.id)
        return Button {
            progress.toggleParagraph(card.id)
        } label: {
            Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 20))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(checked ? Palette.blue : Palette.secondaryInk)
        .accessibilityLabel("\(card.title)，\(checked ? "已完成，取消完成" : "未完成，标记完成")")
    }

    private func linkedText(_ text: String) -> some View {
        Text(QuestReferences.text(text, plain: maps.text))
            .font(CodexType.body)
            .tint(Palette.blue)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func rewardDisplay(_ item: WalkthroughContent.Quest.Item) -> String {
        let suffix = MaterialStock.suffix(item: MaterialStock.idsByName[item.name], inventory: latestMaterialInventory)
        return item.name + suffix + (item.quantity.map { " ×\($0)" } ?? "")
    }

    private func rewardSummary(_ text: String, items: [WalkthroughContent.Quest.Item]) -> String {
        guard let latestMaterialInventory else { return text }
        let names = Set(items.map(\.name)).filter { MaterialStock.idsByName[$0] != nil }
        guard !names.isEmpty else { return text }
        let pattern = names.sorted { $0.count > $1.count }
            .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return text }
        let result = NSMutableString(string: text)
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let name = result.substring(with: match.range)
            let suffix = MaterialStock.suffix(item: MaterialStock.idsByName[name], inventory: latestMaterialInventory)
            result.insert(suffix, at: NSMaxRange(match.range))
        }
        return String(result)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(CodexType.title).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func textSection(_ title: String, _ values: [String]) -> some View {
        let lines = values.filter { !$0.isEmpty }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle(title)
                ForEach(lines.indices, id: \.self) { index in linkedText(lines[index]) }
            }
        }
    }

    @ViewBuilder private func ebookPhotos(for id: String) -> some View {
        if let photos = EbookReference.bundled?.walkthroughImages[id], !photos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("实景参考")
                EbookPhotoList(photos: photos)
            }
        }
    }

    private func assets(_ ids: [String]) -> some View {
        ForEach(content.assets.filter { ids.contains($0.id) }) { asset in
            if let url = asset.bundledURL, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(asset.title)
            }
        }
    }

    private func position(key: String, in storage: Binding<[String: String]>) -> Binding<String?> {
        Binding(get: { storage.wrappedValue[key] }, set: { value in
            if let value { storage.wrappedValue[key] = value }
        })
    }

    private func openQuest(_ id: String) {
        guard quests[id] != nil, path.last != .quest(id) else { return }
        WikiHaptics.selection()
        path.append(.quest(id))
    }

    private func openPaneQuest(_ id: String) {
        guard quests[id] != nil, paneQuestPath.last != id else { return }
        WikiHaptics.selection()
        paneQuestPath.append(id)
    }

    private func openArticle(_ route: Route) {
        guard path.last != .article(route) else { return }
        WikiHaptics.selection()
        path.append(.article(route))
    }
}

private struct SideQuestCompletionMark: View {
    let quest: WalkthroughContent.Quest
    var showsLabel = false
    @Environment(\.sideQuestProgress) private var sideQuestProgress

    var body: some View {
        if let progress = sideQuestProgress, progress.missed.contains(quest.number)
            || progress.locked.contains(quest.number) || progress.mapLocked.contains(quest.number) {
            HStack(spacing: 4) {
                if progress.missed.contains(quest.number) {
                    lockBadge("已错过", tone: .gold)
                }
                if progress.locked.contains(quest.number) {
                    lockBadge("任务未解锁", tone: .gold)
                }
                if progress.mapLocked.contains(quest.number) {
                    lockBadge("相关地区未解锁", tone: .green)
                }
            }
            .padding(.horizontal, showsLabel ? 0 : 6)
            .frame(minHeight: showsLabel ? nil : 44)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(statusIdentifier)
        } else {
            standardMark
        }
    }

    private var statusIdentifier: String {
        showsLabel ? "side-quest-detail-status" : "side-quest-status-" + quest.id
    }

    private func lockBadge(_ title: String, tone: CodexBadge.Tone) -> some View {
        CodexBadge(title: title, tone: tone, symbol: "lock.fill", iconOnly: !showsLabel)
    }

    private var standardMark: some View {
        let complete = sideQuestProgress.map { $0.completed.contains(quest.number) }
        let current = sideQuestProgress?.current.contains(quest.number) == true
        let title = current ? "进行中" : complete.map { $0 ? "已完成" : "未完成" } ?? "未读取存档"
        let symbol = current ? "clock.fill" : complete.map { $0 ? "checkmark.circle.fill" : "circle" } ?? "minus.circle"
        return Group {
            if showsLabel {
                Label(title, systemImage: symbol)
                    .font(CodexType.body)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 20))
                    .frame(width: 44, height: 44)
                    .accessibilityLabel(title)
            }
        }
        .foregroundStyle(current ? Palette.teal : complete == true ? Palette.blue : Palette.secondaryInk)
        .accessibilityIdentifier(statusIdentifier)
    }
}

private struct WalkthroughQuestRow: View {
    let quest: WalkthroughContent.Quest
    var selected = false
    let open: (String) -> Void
    @Environment(\.sideQuestProgress) private var sideQuestProgress

    var body: some View {
        let current = sideQuestProgress?.current.contains(quest.number) == true
        HStack(spacing: 0) {
            SideQuestCompletionMark(quest: quest)

            Button {
                open(quest.id)
            } label: {
                HStack(spacing: 8) {
                    Text("\(quest.number). \(quest.title)")
                        .font(CodexType.body.weight(.semibold))
                        .foregroundStyle(current ? Palette.teal : Palette.ink)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.footnote)
                        .foregroundStyle(Palette.blue)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 8)
                .padding(.trailing, 12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("side-quest-row-" + quest.id)
        }
        .wikiSidebarCard(selected: selected, fill: current ? Palette.tealWash : Palette.card)
    }
}

private struct QuestDirectory<Detail: View>: View {
    private enum Filter: String, CaseIterable {
        case all = "全部", pending = "未完成", complete = "已完成"
    }

    let quests: [WalkthroughContent.Quest]
    let detail: (WalkthroughContent.Quest, @escaping (String) -> Void) -> Detail
    @Environment(\.sideQuestProgress) private var sideQuestProgress
    @Environment(\.chooseSideQuestSaveFolder) private var chooseSaveFolder
    @State private var selection: String?
    @State private var compactDetail: Bool
    @State private var query = ""
    @State private var filter = Filter.pending
    @State private var linkedQuest: String?

    init(quests: [WalkthroughContent.Quest], initial: String?,
         @ViewBuilder detail: @escaping (WalkthroughContent.Quest, @escaping (String) -> Void) -> Detail) {
        self.quests = quests
        self.detail = detail
        _selection = State(initialValue: initial)
        _linkedQuest = State(initialValue: initial)
        _compactDetail = State(initialValue: initial != nil)
    }

    private var results: [WalkthroughContent.Quest] {
        let term = Library.normalizedSearch(query)
        return quests.filter { quest in
            let complete = sideQuestProgress.map { $0.completed.contains(quest.number) }
            return (complete == nil || filter == .all || complete == (filter == .complete))
                && (term.isEmpty || String(quest.number) == term || Library.normalizedSearch(quest.title).contains(term))
        }
    }

    private func open(_ id: String) {
        linkedQuest = results.contains(where: { $0.id == id }) ? nil : id
        selection = id
        compactDetail = true
        WikiHaptics.selection()
    }

    var body: some View {
        WorkspaceLayout { proxy, regular in
            let fold = proxy.wikiActiveFoldFrame
            let selected = results.first { $0.id == selection }
                ?? linkedQuest.flatMap { id in quests.first { $0.id == id } }
                ?? results.first
            if let fold, !fold.isNull, !fold.isEmpty, fold.width >= fold.height {
                VStack(spacing: 0) {
                    pane(selected).padding(.bottom, WikiPaneStyle.foldSpacing).frame(height: fold.minY)
                    Color.clear.frame(height: fold.height)
                    list(selected: selected?.id).padding(.top, WikiPaneStyle.foldSpacing)
                }
            } else if regular && proxy.size.width >= 550 {
                let gap = fold.flatMap { $0.isNull || $0.isEmpty ? nil : $0 }
                HStack(spacing: 0) {
                    list(selected: selected?.id).frame(width: gap?.minX ?? min(270, proxy.size.width * 0.4))
                    if let gap { Color.clear.frame(width: gap.width) } else { Divider() }
                    pane(selected)
                }
            } else if compactDetail, let selected {
                pane(selected)
                    .wikiOuterDetailNavigation(selected.id, in: results.map(\.id), select: open)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("支线列表", systemImage: "list.number") { compactDetail = false }
                        }
                    }
            } else {
                list(selected: nil)
            }
        }
        .navigationTitle("支线任务")
        .onChange(of: filter) { _, _ in linkedQuest = nil }
        .onChange(of: query) { _, _ in linkedQuest = nil }
    }

    @ViewBuilder private func pane(_ quest: WalkthroughContent.Quest?) -> some View {
        if let quest { detail(quest, open).frame(maxWidth: .infinity, maxHeight: .infinity) }
        else { ContentUnavailableView("没有匹配的支线任务", systemImage: "list.number") }
    }

    private func list(selected: String?) -> some View {
        VStack(spacing: 0) {
            TextField("搜索支线名称或编号", text: $query)
                .textFieldStyle(.roundedBorder).padding(.horizontal, WikiPaneStyle.sidebarInset).padding(.top, 8)
            if sideQuestProgress == nil {
                if let chooseSaveFolder {
                    Button("选择存档文件夹", systemImage: "folder", action: chooseSaveFolder)
                        .accessibilityIdentifier("side-quest-save-folder")
                        .padding(12)
                }
            } else {
                Picker("任务状态", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
                }
                .pickerStyle(.segmented)
                .onChange(of: filter) { _, _ in WikiHaptics.selection() }
                .padding(12)
            }

            if results.isEmpty {
                ContentUnavailableView("没有匹配的支线任务", systemImage: "list.bullet")
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: WikiPaneStyle.sidebarSpacing) {
                            ForEach(results) { quest in
                                WalkthroughQuestRow(quest: quest, selected: selected == quest.id, open: open)
                            }
                        }
                        .padding(.horizontal, WikiPaneStyle.sidebarInset)
                        .padding(.bottom, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
                    .onChange(of: selection) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
        .background(Palette.sidebar)
        .navigationBarTitleDisplayMode(.inline)
    }
}
