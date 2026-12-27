import SwiftUI
import UniformTypeIdentifiers

struct SaveEditorPage: View {
    let close: () -> Void

    @AppStorage(TeammateSave.folderBookmarkKey) private var folderBookmark = Data()
    @State private var choosingFolder = false
    @State private var saves: [TeammateSave] = []
    @State private var selectedSlot: Int?
    @State private var rankText = ""
    @State private var loading = false
    @State private var saving = false
    @State private var showingConfirmation = false
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var revision = 0

    private var selectedSave: TeammateSave? {
        selectedSlot.flatMap { slot in saves.first { $0.id == slot } } ?? saves.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("修改存档", systemImage: "slider.horizontal.3")
                            .font(CodexType.title.weight(.semibold))
                        Text("目前支持修改战斗等级（BR）。默认选择修改时间最新的存档，也可以手动切换存档槽位。")
                            .font(CodexType.body)
                            .foregroundStyle(Palette.secondaryInk)

                        if !saves.isEmpty {
                            WikiDropdown(title: "选择存档") {
                                WikiDropdownLabel(value: selectedSave?.label ?? "选择存档", icon: "externaldrive")
                            } rows: { select in
                                ForEach(saves) { save in
                                    WikiDropdownRow(title: "\(save.label) · \(save.date.formatted(date: .abbreviated, time: .shortened))",
                                                    selected: selectedSave?.id == save.id) {
                                        select {
                                            selectedSlot = save.id
                                            rankText = String(save.guildTasks?.battleRank ?? 0)
                                            status = nil
                                        }
                                    }
                                }
                            }

                            HStack(spacing: 12) {
                                Text("当前 BR")
                                    .font(CodexType.body)
                                Spacer()
                                Text("\(selectedSave?.guildTasks?.battleRank ?? 0)")
                                    .font(CodexType.body.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(Palette.secondaryInk)
                            }
                            .padding(12)
                            .background(Palette.paper, in: .rect(cornerRadius: 8))

                            HStack(spacing: 12) {
                                Text("修改为")
                                    .font(CodexType.body)
                                Spacer()
                                TextField("BR", text: $rankText)
                                    .keyboardType(.numberPad)
                                    .multilineTextAlignment(.trailing)
                                    .font(CodexType.body.monospacedDigit().weight(.semibold))
                                    .frame(width: 120)
                                    .textFieldStyle(.roundedBorder)
                                    .accessibilityLabel("新的 BR")
                            }
                            .padding(12)
                            .background(Palette.paper, in: .rect(cornerRadius: 8))

                            Button {
                                showingConfirmation = true
                            } label: {
                                Label(saving ? "正在写入存档" : "保存 BR 修改", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity, minHeight: 48)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(saving || loading || !isValidRank)

                            Text("写入前会在原存档旁创建带时间戳的备份文件。")
                                .font(CodexType.label)
                                .foregroundStyle(Palette.secondaryInk)
                        } else if loading {
                            ProgressView("读取存档")
                                .frame(maxWidth: .infinity, minHeight: 120)
                        } else {
                            ContentUnavailableView {
                                Label("尚未选择游戏存档文件夹", systemImage: "folder")
                            } description: {
                                Text("选择 Mac 或本机保存的游戏存档文件夹。")
                            } actions: {
                                Button("选择存档文件夹") { choosingFolder = true }
                                    .buttonStyle(.borderedProminent)
                            }
                        }

                        if let status {
                            Label(status, systemImage: "checkmark.circle.fill")
                                .foregroundStyle(Palette.teal)
                                .font(CodexType.body)
                        }
                        if let errorMessage {
                            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Palette.gold)
                                .font(CodexType.body)
                        }
                    }
                    .wikiDetailCard()

                    if !saves.isEmpty {
                        Button("重新读取存档", systemImage: "arrow.clockwise") { revision += 1 }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)
            .navigationTitle("修改存档")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("返回", systemImage: "chevron.backward", action: close)
                }
                ToolbarItem(placement: .primaryAction) {
                    WikiDropdown(title: "存档选项") {
                        Label("存档选项", systemImage: "ellipsis.circle")
                    } rows: { select in
                        WikiDropdownRow(title: "重新读取", icon: "arrow.clockwise") {
                            select { revision += 1 }
                        }
                        WikiDropdownRow(title: "选择存档文件夹", icon: "folder") {
                            select { choosingFolder = true }
                        }
                    }
                }
            }
            .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
                do {
                    folderBookmark = try GameMaterialTracking.bookmark(for: result.get())
                    selectedSlot = nil
                    revision += 1
                } catch {
                    if (error as NSError).code != NSUserCancelledError {
                        errorMessage = "无法访问所选文件夹，请重新选择。"
                    }
                }
            }
            .task(id: revision) { await loadSaves() }
            .onChange(of: selectedSlot) { _, _ in
                if let save = selectedSave { rankText = String(save.guildTasks?.battleRank ?? 0) }
            }
            .confirmationDialog("确认修改 \(selectedSave?.label ?? "存档")？", isPresented: $showingConfirmation) {
                Button("备份并写入 BR \(rankText)", role: .destructive) { Task { await writeSave() } }
                Button("取消", role: .cancel) {}
            } message: {
                Text("应用会先备份原存档，再写入新的 BR。游戏读取该存档后会使用修改后的进度。")
            }
        }
    }

    private var isValidRank: Bool {
        guard let value = Int(rankText) else { return false }
        return (0...Int(UInt16.max)).contains(value)
    }

    @MainActor private func loadSaves() async {
        guard !folderBookmark.isEmpty else { saves = []; return }
        loading = true
        errorMessage = nil
        let bookmark = folderBookmark
        let result = await Task.detached(priority: .userInitiated) {
            Result { try TeammateSave.read(folderBookmark: bookmark) }
        }.value
        loading = false
        switch result {
        case .success(let contents):
            saves = contents.saves
            selectedSlot = selectedSlot.flatMap { slot in saves.first { $0.id == slot }?.id } ?? saves.first?.id
            if let selectedSave { rankText = String(selectedSave.guildTasks?.battleRank ?? 0) }
            if contents.unreadable > 0 { errorMessage = "有 \(contents.unreadable) 个无法读取的文件，已跳过。" }
        case .failure(let error):
            saves = []
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    @MainActor private func writeSave() async {
        guard let slot = selectedSave?.id, let battleRank = Int(rankText), isValidRank else { return }
        saving = true
        status = nil
        errorMessage = nil
        let bookmark = folderBookmark
        let result = await Task.detached(priority: .userInitiated) {
            Result { try TeammateSave.updateBattleRank(slot: slot, to: battleRank, folderBookmark: bookmark) }
        }.value
        saving = false
        switch result {
        case .success:
            status = "BR 已更新为 \(battleRank)，原存档已备份。"
            revision += 1
        case .failure(let error):
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
