import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct DocTrackApp: App {
    @StateObject private var viewModel = AppViewModel()
    @StateObject private var updater = Updater()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    var body: some Scene {
        WindowGroup("文档版本管理 · DocTrack") {
            MainWorkspaceView(vm: viewModel, updater: updater)
                .frame(minWidth: 1100, minHeight: 700)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    updater.check(manual: true)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("打开文档目录或文件…") {
                    viewModel.promptOpenFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("创建示例多版本文档库…") {
                    viewModel.createAndOpenDemoRepository()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                if !viewModel.recentFolders.isEmpty {
                    Menu("最近打开的目录") {
                        ForEach(viewModel.recentFolders, id: \.self) { path in
                            Button(path) {
                                viewModel.openFolder(URL(fileURLWithPath: path))
                            }
                        }
                    }
                }
            }

            CommandMenu("版本与视图") {
                Button("刷新仓库状态") {
                    viewModel.refreshRepositoryState()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(!viewModel.isGitRepository)

                Button(viewModel.onlyShowChanges ? "显示完整文档内容" : "仅显示变更内容") {
                    viewModel.onlyShowChanges.toggle()
                }
                .keyboardShortcut("d", modifiers: [.command])
                .disabled(!viewModel.isGitRepository)

                Divider()

                Button("用默认应用打开当前文档") {
                    viewModel.openCurrentDocumentInExternalEditor()
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(viewModel.selectedDocumentPath == nil)

                Button("导出 HTML 差异对比报告…") {
                    viewModel.exportHTMLDiffReport()
                }
                .disabled(viewModel.selectedDocumentPath == nil)
            }
        }
    }
}

// MARK: - Main Workspace Split View

struct MainWorkspaceView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var updater: Updater

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if updater.phase != .idle {
                    UpdateStatusBannerView(updater: updater)
                    Divider()
                }

                if vm.openedFolderURL == nil {
                    WelcomeOnboardingView(vm: vm, updater: updater)
                } else if !vm.isGitRepository {
                    InitRepositoryPromptView(vm: vm)
                } else {
                    NavigationSplitView {
                        RepositorySidebarView(vm: vm, updater: updater)
                            .navigationSplitViewColumnWidth(min: 280, ideal: 310, max: 390)
                    } detail: {
                        DocumentDiffDetailWorkspace(vm: vm)
                    }
                }
            }

            if let toast = vm.statusBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.system(size: 12.5, weight: .medium))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.statusBannerMessage)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                if let url = url {
                    DispatchQueue.main.async {
                        vm.handlePickedURL(url)
                    }
                }
            }
            return true
        }
        .alert("操作提示", isPresented: Binding(
            get: { vm.errorAlertMessage != nil },
            set: { if !$0 { vm.errorAlertMessage = nil } }
        )) {
            Button("确定", role: .cancel) { vm.errorAlertMessage = nil }
        } message: {
            Text(vm.errorAlertMessage ?? "")
        }
        .sheet(item: $vm.tagDialogCommit) { targetCommit in
            TagManagementSheet(vm: vm, commit: targetCommit)
        }
        .sheet(isPresented: Binding(
            get: { vm.rollbackConfirmRevision != nil },
            set: { if !$0 { vm.rollbackConfirmRevision = nil } }
        )) {
            RollbackConfirmationSheet(vm: vm)
        }
    }
}

// MARK: - Left Sidebar (Changes + Commit Box / History / Documents)

private struct RepositorySidebarView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(spacing: 0) {
            // 1. 当前仓库信息头部
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(vm.repoRootURL?.lastPathComponent ?? "未命名目录")
                            .font(.system(size: 13.5, weight: .bold))
                            .lineLimit(1)
                        Text("分支 \(vm.currentBranch) · \(vm.allDocuments.count) 份文档")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Menu {
                        Button("打开其他文件夹或文档…") {
                            vm.promptOpenFolder()
                        }
                        Button("创建示例多版本文档库…") {
                            vm.createAndOpenDemoRepository()
                        }
                        if !vm.recentFolders.isEmpty {
                            Divider()
                            ForEach(vm.recentFolders, id: \.self) { path in
                                Button((path as NSString).lastPathComponent + " — " + path) {
                                    vm.openFolder(URL(fileURLWithPath: path))
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("切换文档目录")

                    Button {
                        vm.refreshRepositoryState()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .help("刷新目录变更状态 (⌘R)")
                }

                // 自动保存快照开关与版本检查入口
                HStack(spacing: 6) {
                    Toggle(isOn: $vm.autoSnapshotEnabled) {
                        HStack(spacing: 4) {
                            Image(systemName: vm.autoSnapshotEnabled ? "bolt.circle.fill" : "bolt.circle")
                                .foregroundStyle(vm.autoSnapshotEnabled ? .green : .secondary)
                            Text("保存自动快照")
                                .font(.system(size: 11.5))
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Spacer()

                    Button {
                        updater.check(manual: true)
                    } label: {
                        HStack(spacing: 3) {
                            if updater.hasAvailableUpdate {
                                Circle()
                                    .fill(Color.orange)
                                    .frame(width: 6, height: 6)
                            }
                            Text(updater.hasAvailableUpdate ? "有新版本" : "v\(updater.currentVersion) 检查更新")
                                .font(.system(size: 10.5))
                                .foregroundStyle(updater.hasAvailableUpdate ? .orange : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("检查 GitHub 是否有新版本发布")
                }
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            // 2. 三模式分段切换
            Picker("", selection: $vm.sidebarSection) {
                Text("待提交 (\(vm.workingChanges.count))").tag(SidebarSection.changes)
                Text("版本历史").tag(SidebarSection.history)
                Text("按文档查看").tag(SidebarSection.documents)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            Divider()

            // 3. 模式对应内容列表
            switch vm.sidebarSection {
            case .changes:
                SidebarWorkingChangesList(vm: vm)
            case .history:
                SidebarCommitHistoryList(vm: vm)
            case .documents:
                SidebarDocumentsTimelineList(vm: vm)
            }
        }
    }
}

private struct SidebarWorkingChangesList: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            if vm.workingChanges.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("工作区干净，暂无未提交变更")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("直接在 Word 或 Excel 中修改并保存原文件，无需改名 v1/v2，变更将自动显示在此处。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(vm.workingChanges, selection: Binding(
                    get: { vm.selectedDocumentPath },
                    set: { if let path = $0 { vm.selectWorkingChangeDocument(path) } }
                )) { item in
                    HStack(spacing: 8) {
                        Toggle("", isOn: Binding(
                            get: { vm.selectedPathsToCommit.contains(item.relativePath) },
                            set: { checked in
                                if checked {
                                    vm.selectedPathsToCommit.insert(item.relativePath)
                                } else {
                                    vm.selectedPathsToCommit.remove(item.relativePath)
                                }
                            }
                        ))
                        .labelsHidden()

                        DocFormatBadge(kind: item.docKind)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.fileName)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            if item.relativePath != item.fileName {
                                Text(item.relativePath)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer()

                        FileStatusBadge(kind: item.kind)
                    }
                    .padding(.vertical, 2)
                    .tag(item.relativePath)
                }
                .listStyle(.sidebar)
            }

            Divider()

            // 底部版本提交与打标签面板（替代文件名加 _v1 / _v2）
            VStack(alignment: .leading, spacing: 8) {
                TextField("版本变更摘要（如：完成评审意见修改）", text: $vm.commitMessageInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5))

                HStack(spacing: 6) {
                    Image(systemName: "tag")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    TextField("可选版本标签（如 \(vm.suggestedNextTag)）", text: $vm.commitTagInput)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12))

                    Button("+ \(vm.suggestedNextTag)") {
                        vm.commitTagInput = vm.suggestedNextTag
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("一键填入下一个递增版本号标签")
                }

                Button {
                    vm.performCommit()
                } label: {
                    HStack {
                        Image(systemName: "checkmark.seal.fill")
                        Text(vm.commitTagInput.trimmingCharacters(in: .whitespaces).isEmpty
                             ? "提交文档版本 (\(vm.selectedPathsToCommit.count))"
                             : "提交并打标 🏷 \(vm.commitTagInput.trimmingCharacters(in: .whitespaces))")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(vm.workingChanges.isEmpty || vm.selectedPathsToCommit.isEmpty)
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }
}

private struct SidebarCommitHistoryList: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 0) {
            if vm.allCommits.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 26))
                        .foregroundStyle(.secondary)
                    Text("尚无历史版本记录")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(vm.allCommits, selection: Binding(
                    get: { vm.selectedHistoryCommit },
                    set: { if let c = $0 { vm.selectCommitInHistory(c) } }
                )) { commit in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            ForEach(commit.tags, id: \.self) { tag in
                                Text("🏷 \(tag)")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.indigo)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.indigo.opacity(0.14), in: Capsule())
                            }
                            if commit.isAutoSnapshot {
                                Text("⚡快照")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.teal)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.teal.opacity(0.14), in: Capsule())
                            }
                            Spacer()
                            Text(commit.shortHash)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }

                        Text(commit.subject)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(2)

                        HStack {
                            Text(commit.author)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(commit.formattedDate)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .contextMenu {
                        Button("添加 / 修改版本标签 (v1, v2…)…") {
                            vm.tagDialogInput = commit.tags.first ?? vm.suggestedNextTag
                            vm.tagDialogCommit = commit
                        }
                        ForEach(commit.tags, id: \.self) { tag in
                            Button("删除标签 \(tag)", role: .destructive) {
                                vm.removeTag(tag)
                            }
                        }
                    }
                    .tag(commit)
                }
                .listStyle(.sidebar)

                // 选中提交所涉及的文档子列表
                if let activeCommit = vm.selectedHistoryCommit {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("该次提交涉及的文档 (\(vm.commitChangedFiles.count))")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                vm.tagDialogInput = activeCommit.tags.first ?? vm.suggestedNextTag
                                vm.tagDialogCommit = activeCommit
                            } label: {
                                Label("打版本标签", systemImage: "tag")
                                    .font(.system(size: 11))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        ForEach(vm.commitChangedFiles) { fc in
                            Button {
                                vm.selectDocumentWithinHistoryCommit(commit: activeCommit, fileChange: fc)
                            } label: {
                                HStack(spacing: 6) {
                                    DocFormatBadge(kind: fc.docKind)
                                    Text(fc.fileName)
                                        .font(.system(size: 12))
                                        .lineLimit(1)
                                    Spacer()
                                    FileStatusBadge(kind: fc.kind)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(vm.selectedDocumentPath == fc.relativePath ? Color.accentColor.opacity(0.16) : Color.clear)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor))
                }
            }
        }
    }
}

private struct SidebarDocumentsTimelineList: View {
    @ObservedObject var vm: AppViewModel

    private var filteredDocs: [String] {
        let q = vm.documentFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vm.allDocuments }
        return vm.allDocuments.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("筛选文件名…", text: $vm.documentFilterText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
                .padding(8)

            List(filteredDocs, id: \.self, selection: Binding(
                get: { vm.selectedDocumentPath },
                set: { if let p = $0 { vm.selectTrackedDocument(p) } }
            )) { docPath in
                HStack(spacing: 8) {
                    if let dk = SupportedDocumentKind.detect(forPath: docPath) {
                        DocFormatBadge(kind: dk)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text((docPath as NSString).lastPathComponent)
                            .font(.system(size: 12.5, weight: .medium))
                            .lineLimit(1)
                        if docPath != (docPath as NSString).lastPathComponent {
                            Text(docPath)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if let dirty = vm.workingChanges.first(where: { $0.relativePath == docPath }) {
                        FileStatusBadge(kind: dirty.kind)
                    }
                }
                .padding(.vertical, 2)
                .tag(docPath)
            }
            .listStyle(.sidebar)

            if let selectedDoc = vm.selectedDocumentPath, !vm.documentCommits.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("「\((selectedDoc as NSString).lastPathComponent)」专属版本时间线 (\(vm.documentCommits.count))")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(vm.documentCommits.enumerated()), id: \.element.id) { idx, c in
                                Button {
                                    vm.targetRevision = .commit(
                                        hash: c.hash,
                                        shortHash: c.shortHash,
                                        label: c.displayVersionLabel,
                                        historicalPath: c.historicalFilePath
                                    )
                                    if idx + 1 < vm.documentCommits.count {
                                        let prev = vm.documentCommits[idx + 1]
                                        vm.baseRevision = .commit(
                                            hash: prev.hash,
                                            shortHash: prev.shortHash,
                                            label: prev.displayVersionLabel,
                                            historicalPath: prev.historicalFilePath
                                        )
                                    } else {
                                        vm.baseRevision = .empty
                                    }
                                    vm.recomputeDiff()
                                } label: {
                                    HStack(spacing: 6) {
                                        if let firstTag = c.tags.first {
                                            Text("🏷 \(firstTag)")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundStyle(.indigo)
                                        } else {
                                            Text(c.shortHash)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(c.subject)
                                            .font(.system(size: 11.5))
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.04)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 170)
                }
                .padding(10)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
    }
}

// MARK: - Right Detail Workspace (Version Selector + Toolbar + Diff Canvas)

private struct DocumentDiffDetailWorkspace: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        if let docPath = vm.selectedDocumentPath {
            VStack(spacing: 0) {
                // 1. 文档标题与操作工具栏
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        if let dk = SupportedDocumentKind.detect(forPath: docPath) {
                            DocFormatBadge(kind: dk)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text((docPath as NSString).lastPathComponent)
                                .font(.system(size: 15.5, weight: .bold))
                            if docPath != (docPath as NSString).lastPathComponent {
                                Text(docPath)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        Button {
                            vm.openCurrentDocumentInExternalEditor()
                        } label: {
                            Label("打开编辑", systemImage: "square.and.pencil")
                        }
                        .help("在 Microsoft Word / Excel / WPS 中直接打开编辑 (⌘E)")

                        Button {
                            vm.revealCurrentDocumentInFinder()
                        } label: {
                            Label("访达", systemImage: "folder")
                        }
                        .help("在访达中定位该文档")

                        Menu {
                            Button("导出「对比目标」版本无损原件…") {
                                vm.exportDocumentCopy(revision: vm.targetRevision)
                            }
                            .disabled(vm.targetRevision == .empty)

                            Button("导出「基准版本」无损原件…") {
                                vm.exportDocumentCopy(revision: vm.baseRevision)
                            }
                            .disabled(vm.baseRevision == .empty)

                            Divider()

                            Button("导出 HTML 可视化差异对比报告…") {
                                vm.exportHTMLDiffReport()
                            }
                        } label: {
                            Label("导出…", systemImage: "square.and.arrow.up")
                        }
                        .fixedSize()

                        if case .commit(_, _, let label, _) = vm.targetRevision {
                            Button {
                                vm.rollbackConfirmRevision = vm.targetRevision
                            } label: {
                                Label("回退到此版本", systemImage: "arrow.uturn.backward")
                            }
                            .help("将工作区文档恢复到 \(label)")
                        } else if case .commit(_, _, let baseLabel, _) = vm.baseRevision {
                            Button {
                                vm.rollbackConfirmRevision = vm.baseRevision
                            } label: {
                                Label("恢复至基准版本", systemImage: "arrow.uturn.backward")
                            }
                            .help("放弃未提交修改或恢复到 \(baseLabel)")
                        }
                    }

                    // 2. 任意跨版本对比选择器 + 筛选栏
                    HStack(spacing: 8) {
                        Text("基准:")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Picker("", selection: Binding(
                            get: { vm.baseRevision },
                            set: { vm.baseRevision = $0; vm.recomputeDiff() }
                        )) {
                            ForEach(vm.availableRevisions, id: \.self) { rev in
                                Text(rev.displayTitle).tag(rev)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 270)

                        Button {
                            vm.swapRevisions()
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("交换基准版本与对比目标版本")

                        Text("目标:")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Picker("", selection: Binding(
                            get: { vm.targetRevision },
                            set: { vm.targetRevision = $0; vm.recomputeDiff() }
                        )) {
                            ForEach(vm.availableRevisions, id: \.self) { rev in
                                Text(rev.displayTitle).tag(rev)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 270)

                        Spacer()

                        if SupportedDocumentKind.detect(forPath: docPath) != .word {
                            Toggle("显示公式(fx)", isOn: $vm.showFormulasAlways)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 12))
                        }

                        Picker("", selection: $vm.onlyShowChanges) {
                            Text("仅看变更").tag(true)
                            Text("全部内容").tag(false)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 148)

                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            TextField("搜索内容…", text: $vm.searchQuery)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .frame(width: 115)
                            if !vm.searchQuery.isEmpty {
                                Button {
                                    vm.searchQuery = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(nsColor: .windowBackgroundColor))

                Divider()

                if vm.selectedDocumentHasHiddenWorkingChanges {
                    HStack(spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.orange)
                        Text("当前正在对比历史提交版本，该文档在本地工作区有最新未提交修改。")
                            .font(.system(size: 12.5, weight: .medium))
                        Spacer()
                        Button("立即查看最新未提交修改") {
                            vm.switchToLatestWorkingChanges()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.10))

                    Divider()
                }

                // 3. 差异画布主体
                switch vm.diffPayload {
                case .none:
                    EmptyDiffStateView(
                        icon: "doc.text.magnifyingglass",
                        title: "从左侧选择一份 Word 或 Excel 文档查看版本变更",
                        subtitle: "支持任意历史版本之间跨代对比、无损导出原件副本及一键回退。"
                    )
                case .loading:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在解析 OOXML 文档结构并计算语义差异…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                case .error(let msg):
                    EmptyDiffStateView(
                        icon: "exclamationmark.triangle.fill",
                        title: "文档结构解析失败",
                        subtitle: msg
                    )

                case .word(let wordDiff):
                    WordDiffCanvasView(
                        diff: wordDiff,
                        onlyShowChanges: vm.onlyShowChanges,
                        searchQuery: vm.searchQuery
                    )

                case .spreadsheet(let wbDiff):
                    SpreadsheetDiffCanvasView(
                        diff: wbDiff,
                        selectedSheetName: $vm.selectedSheetName,
                        onlyShowChanges: vm.onlyShowChanges,
                        showFormulasAlways: vm.showFormulasAlways,
                        searchQuery: vm.searchQuery
                    ) { sheetName, newMode in
                        vm.updateSheetAlignmentMode(sheetName: sheetName, mode: newMode)
                    }
                }
            }
        } else {
            EmptyDiffStateView(
                icon: "doc.on.doc",
                title: "尚未选择文档",
                subtitle: "请在左侧「待提交」「版本历史」或「按文档查看」中点选任意 Word (.docx) 或 Excel (.xlsx / .csv) 文件。"
            )
        }
    }
}

// MARK: - Welcome & Repository Initialization Views

private struct WelcomeOnboardingView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(spacing: 26) {
            VStack(spacing: 10) {
                Image(systemName: "doc.badge.clock")
                    .font(.system(size: 52))
                    .foregroundStyle(Color.accentColor)

                Text("文档版本管理 · DocTrack")
                    .font(.system(size: 24, weight: .bold))

                Text("像管理代码一样管理 Word 与 Excel 文档——保持文件名唯一干净，告别 _v1、_v2 副本堆积。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 560)
            }

            HStack(spacing: 14) {
                FeatureHighlightCard(
                    icon: "doc.richtext",
                    color: .blue,
                    title: "Word 字符与表格级对比",
                    desc: "解析 .docx 章节大纲、段落字符增删、内嵌表格行列改动、图片替换与批注演进。"
                )
                FeatureHighlightCard(
                    icon: "tablecells.badge.ellipsis",
                    color: .green,
                    title: "Excel 智能主键与公式双对比",
                    desc: "按主键 ID 列对齐行，中间插删行绝不产生整表错位标红；精准区分公式修改与计算值重算。"
                )
                FeatureHighlightCard(
                    icon: "tag.fill",
                    color: .indigo,
                    title: "Git 无损存储 + 版本标签",
                    desc: "100% 原样保留原始排版样式与公式，支持打标 v1.0 / v2.0、保存自动快照与无损回退导出。"
                )
            }
            .frame(maxWidth: 780)

            HStack(spacing: 14) {
                Button {
                    vm.promptOpenFolder()
                } label: {
                    Label("打开文档文件夹或文档…", systemImage: "folder.badge.plus")
                        .font(.system(size: 13.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    vm.createAndOpenDemoRepository()
                } label: {
                    Label("创建示例文档库立即体验…", systemImage: "sparkles")
                        .font(.system(size: 13.5))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            Text("提示：也可直接将文件夹或 .docx / .xlsx 文件拖拽到此窗口中打开")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)

            HStack(spacing: 10) {
                Text("当前版本 v\(updater.currentVersion)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Text("·")
                    .foregroundStyle(.tertiary)
                Button {
                    updater.check(manual: true)
                } label: {
                    Label(updater.hasAvailableUpdate ? "发现新版本，点击查看" : "检查更新", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11.5, weight: updater.hasAvailableUpdate ? .semibold : .regular))
                        .foregroundStyle(updater.hasAvailableUpdate ? Color.orange : Color.accentColor)
                }
                .buttonStyle(.plain)
            }

            if !vm.recentFolders.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近打开")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(vm.recentFolders.prefix(5), id: \.self) { path in
                        Button {
                            vm.openFolder(URL(fileURLWithPath: path))
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                    .foregroundStyle(Color.accentColor)
                                Text((path as NSString).lastPathComponent)
                                    .fontWeight(.medium)
                                Text(path)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: 560)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FeatureHighlightCard: View {
    let icon: String
    let color: Color
    let title: String
    let desc: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
            Text(desc)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

private struct InitRepositoryPromptView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "shippingbox.and.arrow.backward")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentColor)

            Text("该目录尚未启用版本跟踪")
                .font(.system(size: 19, weight: .bold))

            if let folder = vm.openedFolderURL {
                Text(folder.path)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Text("检测到目录内共有 \(vm.nonRepoDetectedDocs.count) 份 Word / Excel / CSV 文档。初始化后将在该目录创建标准 `.git` 版本库并自动忽略 `~$` 临时锁文件，不会修改任何现有文档内容。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)

            if !vm.nonRepoDetectedDocs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(vm.nonRepoDetectedDocs.prefix(15), id: \.self) { doc in
                            HStack(spacing: 8) {
                                if let dk = SupportedDocumentKind.detect(forPath: doc) {
                                    DocFormatBadge(kind: dk)
                                }
                                Text(doc)
                                    .font(.system(size: 12))
                                Spacer()
                            }
                        }
                    }
                    .padding(10)
                }
                .frame(maxWidth: 460, maxHeight: 160)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            }

            HStack(spacing: 12) {
                Button {
                    vm.initializeCurrentFolderAsRepo(createInitialBaseline: true)
                } label: {
                    Text(vm.nonRepoDetectedDocs.isEmpty ? "初始化空版本库" : "初始化并将现有文档存为 v1.0 基线（推荐）")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                if !vm.nonRepoDetectedDocs.isEmpty {
                    Button("仅初始化（暂不提交）") {
                        vm.initializeCurrentFolderAsRepo(createInitialBaseline: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }

                Button("重选目录…") {
                    vm.promptOpenFolder()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Tag & Rollback Sheets

private struct TagManagementSheet: View {
    @ObservedObject var vm: AppViewModel
    let commit: GitCommitRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("为历史提交设置版本标签")
                .font(.system(size: 15, weight: .bold))

            Text("提交：\(commit.shortHash) · \(commit.subject)")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            TextField("输入版本标签（如 v1.0、v2.0、评审定稿版）", text: $vm.tagDialogInput)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("取消") {
                    vm.tagDialogCommit = nil
                }
                Button("保存标签") {
                    vm.saveTagOnCommit(commit, tagName: vm.tagDialogInput)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vm.tagDialogInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

private struct RollbackConfirmationSheet: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("确认回退文档版本")
                .font(.system(size: 15, weight: .bold))

            if let doc = vm.selectedDocumentPath, let rev = vm.rollbackConfirmRevision {
                Text("即将把「\((doc as NSString).lastPathComponent)」的工作区文件内容无损恢复为：\n\(rev.displayTitle)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            Toggle("若当前文件存在未提交修改，回退前先自动保存一份备份快照（推荐）", isOn: $vm.backupBeforeRollback)
                .font(.system(size: 12.5))

            HStack {
                Spacer()
                Button("取消") {
                    vm.rollbackConfirmRevision = nil
                }
                Button("确认回退") {
                    vm.executeRollback()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Small Reusable Badges

private struct DocFormatBadge: View {
    let kind: SupportedDocumentKind

    var body: some View {
        Text(kind.badgeTitle)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bgColor, in: RoundedRectangle(cornerRadius: 4))
    }

    private var bgColor: Color {
        switch kind {
        case .word: return Color(red: 0.15, green: 0.39, blue: 0.82)
        case .excel: return Color(red: 0.09, green: 0.52, blue: 0.28)
        case .csv: return Color(red: 0.08, green: 0.55, blue: 0.58)
        }
    }
}

private struct FileStatusBadge: View {
    let kind: FileChangeKind

    var body: some View {
        Text(kind.shortCode)
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .foregroundStyle(fgColor)
            .frame(width: 19, height: 19)
            .background(fgColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            .help(kind.rawValue)
    }

    private var fgColor: Color {
        switch kind {
        case .added: return .green
        case .modified: return .orange
        case .deleted: return .red
        case .renamed: return .blue
        }
    }
}

// MARK: - GitHub Auto-Update Status & Action Banner

private struct UpdateStatusBannerView: View {
    @ObservedObject var updater: Updater

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch updater.phase {
            case .idle:
                EmptyView()

            case .checking:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在连接 GitHub 检查新版本…")
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("关闭") { updater.dismiss() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12))
                }

            case .upToDate:
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("当前已是最新版本（v\(updater.currentVersion)）")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button("关闭") { updater.dismiss() }
                        .buttonStyle(.borderless)
                        .font(.system(size: 12))
                }

            case .available(let release):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.indigo)
                        Text("发现 GitHub 新版本 \(release.tag)（当前 v\(updater.currentVersion)）")
                            .font(.system(size: 12.5, weight: .semibold))

                        if !release.notes.isEmpty {
                            Button(updater.expandNotes ? "收起更新说明" : "查看更新说明") {
                                updater.expandNotes.toggle()
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }

                        Spacer()

                        Button("忽略此版本") {
                            updater.dismiss(skipVersion: true)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button {
                            updater.startUpdate(release)
                        } label: {
                            Text(release.zipURL != nil ? "一键下载并升级重启" : "前往发布页下载")
                                .fontWeight(.semibold)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button {
                            updater.dismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }

                    if updater.expandNotes && !release.notes.isEmpty {
                        Text(release.notes)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                    }
                }

            case .downloading(let release, let progress):
                HStack(spacing: 12) {
                    ProgressView(value: progress ?? 0.0, total: 1.0)
                        .progressViewStyle(.linear)
                        .frame(width: 180)
                    let pct = progress.map { "\(Int(($0 * 100).rounded()))%" } ?? "连接中…"
                    Text("正在下载 \(release.tag) 更新包（\(pct)）…")
                        .font(.system(size: 12.5))
                    Spacer()
                    Button("取消") {
                        updater.cancelDownload()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

            case .installing(let release):
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在校验 SHA-256 签名并原地安装 \(release.tag)，即将自动重启应用…")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }

            case .failed(let message, let fallbackURL):
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.system(size: 12.5))
                        .lineLimit(2)
                    Spacer()
                    Button("前往 GitHub 发布页") {
                        NSWorkspace.shared.open(fallbackURL)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    Button("关闭") {
                        updater.dismiss()
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(Color.indigo.opacity(0.07))
    }
}
