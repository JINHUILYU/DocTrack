import Foundation
import SwiftUI
import AppKit

public enum SidebarSection: String, CaseIterable, Identifiable {
    case changes = "待提交"
    case history = "版本历史"
    case documents = "按文档查看"

    public var id: String { rawValue }
}

public enum DiffPayload: Equatable {
    case none
    case loading
    case error(String)
    case word(WordDocumentDiff)
    case spreadsheet(SpreadsheetWorkbookDiff)
}

@MainActor
public final class AppViewModel: ObservableObject {
    // MARK: - Repository State
    @Published public var openedFolderURL: URL?
    @Published public var repoRootURL: URL?
    @Published public var isGitRepository: Bool = false
    @Published public var currentBranch: String = "main"
    @Published public var nonRepoDetectedDocs: [String] = []
    @Published public var recentFolders: [String] = []

    // MARK: - Navigation & Lists
    @Published public var sidebarSection: SidebarSection = .changes
    @Published public var workingChanges: [WorkingFileChange] = []
    @Published public var allCommits: [GitCommitRecord] = []
    @Published public var allDocuments: [String] = []
    @Published public var allTags: [String] = []

    // Selection State
    @Published public var selectedDocumentPath: String?
    @Published public var selectedHistoryCommit: GitCommitRecord?
    @Published public var commitChangedFiles: [WorkingFileChange] = []
    @Published public var documentCommits: [GitCommitRecord] = []

    // Diff Revision Endpoints
    @Published public var availableRevisions: [DocumentRevision] = []
    @Published public var baseRevision: DocumentRevision = .empty
    @Published public var targetRevision: DocumentRevision = .workingTree

    // Diff Output & Display Controls
    @Published public var diffPayload: DiffPayload = .none
    @Published public var onlyShowChanges: Bool = true
    @Published public var showFormulasAlways: Bool = true
    @Published public var searchQuery: String = ""
    @Published public var documentFilterText: String = ""

    // Excel Per-Sheet Controls
    @Published public var selectedSheetName: String?
    @Published public var sheetAlignmentModes: [String: SpreadsheetAlignmentMode] = [:]

    // Commit & Tag Form
    @Published public var commitMessageInput: String = ""
    @Published public var commitTagInput: String = ""
    @Published public var selectedPathsToCommit: Set<String> = []

    // Auto-Save Snapshot
    @Published public var autoSnapshotEnabled: Bool = false {
        didSet {
            persistAutoSnapshotPreference()
        }
    }

    // Alerts & Dialogs
    @Published public var statusBannerMessage: String?
    @Published public var errorAlertMessage: String?
    @Published public var tagDialogCommit: GitCommitRecord?
    @Published public var tagDialogInput: String = ""
    @Published public var rollbackConfirmRevision: DocumentRevision?
    @Published public var backupBeforeRollback: Bool = true

    private struct DiskFileFingerprint: Equatable {
        let modificationTimeInterval: TimeInterval
        let fileSize: UInt64
    }

    private var watcher: SnapshotWatcher?
    private var appActiveObserver: NSObjectProtocol?
    private var diskPollTimer: Timer?
    private var lastKnownDiskFingerprints: [String: DiskFileFingerprint] = [:]
    private var diffTaskGeneration: Int = 0
    private var cachedOldWorkbook: SpreadsheetWorkbook?
    private var cachedNewWorkbook: SpreadsheetWorkbook?

    private let recentFoldersDefaultsKey = "DocTrack.RecentFolders"
    private let lastOpenedFolderKey = "DocTrack.LastOpenedFolder"

    public init() {
        let savedRecents = UserDefaults.standard.stringArray(forKey: recentFoldersDefaultsKey) ?? []
        self.recentFolders = savedRecents.filter { FileManager.default.fileExists(atPath: $0) }

        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.pollDiskChangesIfNeeded()
            }
        }

        diskPollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollDiskChangesIfNeeded()
            }
        }

        if let lastPath = UserDefaults.standard.string(forKey: lastOpenedFolderKey),
           FileManager.default.fileExists(atPath: lastPath) {
            openFolder(URL(fileURLWithPath: lastPath))
        }
    }

    deinit {
        if let obs = appActiveObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        diskPollTimer?.invalidate()
    }

    // MARK: - Folder & Repository Lifecycle

    public func promptOpenFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择要管理版本的文档目录或文档文件"
        panel.message = "可选择包含 Word (.docx) / Excel (.xlsx, .csv) 的文件夹，或直接点选单个文档（将自动打开其所在目录）。"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let picked = panel.url {
            handlePickedURL(picked)
        }
    }

    public func handlePickedURL(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            openFolder(url, focusDocumentName: nil)
        } else {
            let parent = url.deletingLastPathComponent()
            openFolder(parent, focusDocumentName: url.lastPathComponent)
        }
    }

    public func openFolder(_ folderURL: URL, focusDocumentName: String? = nil) {
        watcher?.stop()
        watcher = nil

        let standardized = folderURL.standardizedFileURL
        self.openedFolderURL = standardized

        let detection = GitService.detectRepository(at: standardized)
        if detection.isRepo, let root = detection.rootURL {
            self.isGitRepository = true
            self.repoRootURL = root
            self.currentBranch = detection.currentBranch ?? "main"
            self.nonRepoDetectedDocs = []
            loadAutoSnapshotPreference(for: root)
            recordRecentFolder(root)
            lastKnownDiskFingerprints = captureDiskFingerprints(in: root)
            startWatching(directory: root)
            refreshRepositoryState(preferredDocName: focusDocumentName)
        } else {
            self.isGitRepository = false
            self.repoRootURL = nil
            self.currentBranch = "main"
            self.nonRepoDetectedDocs = GitService.scanNonRepoDocuments(in: standardized)
            self.workingChanges = []
            self.allCommits = []
            self.allDocuments = nonRepoDetectedDocs
            self.selectedDocumentPath = nil
            self.diffPayload = .none
            recordRecentFolder(standardized)
        }
    }

    public func initializeCurrentFolderAsRepo(createInitialBaseline: Bool) {
        guard let folder = openedFolderURL else { return }
        do {
            try GitService.initializeRepository(at: folder)
            if createInitialBaseline {
                let docs = GitService.scanNonRepoDocuments(in: folder)
                if !docs.isEmpty {
                    _ = try GitService.commitDocuments(
                        repoRoot: folder,
                        relativePaths: docs,
                        message: "初始化文档基线版本",
                        tagName: "v1.0"
                    )
                }
            }
            showToast(createInitialBaseline ? "已初始化版本库并创建 v1.0 初始基线" : "已初始化 Git 文档版本库")
            openFolder(folder)
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func createAndOpenDemoRepository() {
        let panel = NSSavePanel()
        panel.title = "创建多版本 Word & Excel 示例文档库"
        panel.message = "将在所选位置创建包含 v1.0、v2.0 及未提交修订草稿的示例文件夹。"
        panel.nameFieldStringValue = "DocTrack示例文档库"
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let targetURL = panel.url {
            do {
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    let contents = (try? FileManager.default.contentsOfDirectory(atPath: targetURL.path)) ?? []
                    if !contents.isEmpty {
                        errorAlertMessage = "目标文件夹非空，请选择一个新的目录名称以创建示例库。"
                        return
                    }
                }
                try DemoGenerator.createSampleRepository(at: targetURL)
                openFolder(targetURL)
                showToast("已生成示例库（含 v1.0 → v2.0 演进与工作区草稿）")
            } catch {
                errorAlertMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Refresh & Synchronize State

    public func refreshRepositoryState(preferredDocName: String? = nil) {
        guard isGitRepository, let root = repoRootURL else { return }
        do {
            let changes = try GitService.workingTreeChanges(repoRoot: root)
            let commits = try GitService.commitHistory(repoRoot: root, limit: 250)
            let docs = try GitService.allWorkspaceDocuments(repoRoot: root)
            let tags = GitService.listAllTags(repoRoot: root)

            self.workingChanges = changes
            self.allCommits = commits
            self.allDocuments = docs
            self.allTags = tags

            // 同步待提交勾选集合
            let currentChangePaths = Set(changes.map(\.relativePath))
            if selectedPathsToCommit.isEmpty {
                selectedPathsToCommit = currentChangePaths
            } else {
                let kept = selectedPathsToCommit.intersection(currentChangePaths)
                selectedPathsToCommit = kept.isEmpty ? currentChangePaths : kept
            }

            // 若指定了优先聚焦文件名
            if let focus = preferredDocName,
               let matchedPath = docs.first(where: { ($0 as NSString).lastPathComponent == focus || $0 == focus }) {
                if changes.contains(where: { $0.relativePath == matchedPath }) {
                    sidebarSection = .changes
                    selectWorkingChangeDocument(matchedPath)
                } else {
                    sidebarSection = .documents
                    selectTrackedDocument(matchedPath)
                }
                return
            }

            // 默认聚焦逻辑
            if selectedDocumentPath == nil {
                if let firstChange = changes.first {
                    sidebarSection = .changes
                    selectWorkingChangeDocument(firstChange.relativePath)
                } else if let latestCommit = commits.first {
                    sidebarSection = .history
                    selectCommitInHistory(latestCommit)
                } else if let firstDoc = docs.first {
                    sidebarSection = .documents
                    selectTrackedDocument(firstDoc)
                }
            } else if let activeDoc = selectedDocumentPath {
                rebuildRevisionsForSelectedDocument(activeDoc, preserveCurrentSelection: true)
                recomputeDiff()
            }
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    // MARK: - Selection Handlers across 3 Tabs

    public func selectWorkingChangeDocument(_ relativePath: String) {
        guard let root = repoRootURL else { return }
        selectedDocumentPath = relativePath
        sheetAlignmentModes.removeAll()
        selectedSheetName = nil

        let fileHistory = (try? GitService.commitHistory(repoRoot: root, forDocument: relativePath, limit: 100)) ?? []
        self.documentCommits = fileHistory
        self.availableRevisions = buildRevisionOptions(from: fileHistory, includeWorkingTree: true)

        if let latestCommit = fileHistory.first {
            baseRevision = .commit(
                hash: latestCommit.hash,
                shortHash: latestCommit.shortHash,
                label: latestCommit.displayVersionLabel,
                historicalPath: latestCommit.historicalFilePath
            )
        } else {
            baseRevision = .empty
        }
        targetRevision = .workingTree
        recomputeDiff()
    }

    public func selectCommitInHistory(_ commit: GitCommitRecord) {
        guard let root = repoRootURL else { return }
        selectedHistoryCommit = commit
        let changed = (try? GitService.changedDocuments(repoRoot: root, inCommit: commit.hash)) ?? []
        self.commitChangedFiles = changed

        if let first = changed.first {
            selectDocumentWithinHistoryCommit(commit: commit, fileChange: first)
        } else {
            diffPayload = .none
        }
    }

    public func selectDocumentWithinHistoryCommit(commit: GitCommitRecord, fileChange: WorkingFileChange) {
        guard let root = repoRootURL else { return }
        selectedDocumentPath = fileChange.relativePath
        sheetAlignmentModes.removeAll()
        selectedSheetName = nil

        let fileHistory = (try? GitService.commitHistory(repoRoot: root, forDocument: fileChange.relativePath, limit: 150)) ?? []
        self.documentCommits = fileHistory
        self.availableRevisions = buildRevisionOptions(
            from: fileHistory,
            includeWorkingTree: FileManager.default.fileExists(atPath: root.appendingPathComponent(fileChange.relativePath).path)
        )

        targetRevision = .commit(
            hash: commit.hash,
            shortHash: commit.shortHash,
            label: commit.displayVersionLabel,
            historicalPath: fileChange.relativePath
        )

        if fileChange.kind == .added {
            baseRevision = .empty
        } else if let idx = fileHistory.firstIndex(where: { $0.hash == commit.hash }),
                  idx + 1 < fileHistory.count {
            let prev = fileHistory[idx + 1]
            baseRevision = .commit(
                hash: prev.hash,
                shortHash: prev.shortHash,
                label: prev.displayVersionLabel,
                historicalPath: prev.historicalFilePath
            )
        } else if let parent = GitService.parentCommit(repoRoot: root, of: commit.hash) {
            let parentPath = fileChange.oldRelativePath ?? fileChange.relativePath
            baseRevision = .commit(
                hash: parent.hash,
                shortHash: parent.shortHash,
                label: parent.displayVersionLabel,
                historicalPath: parentPath
            )
        } else {
            baseRevision = .empty
        }

        recomputeDiff()
    }

    public func selectTrackedDocument(_ relativePath: String) {
        guard let root = repoRootURL else { return }
        selectedDocumentPath = relativePath
        sheetAlignmentModes.removeAll()
        selectedSheetName = nil

        let fileHistory = (try? GitService.commitHistory(repoRoot: root, forDocument: relativePath, limit: 150)) ?? []
        self.documentCommits = fileHistory
        let isDirty = workingChanges.contains(where: { $0.relativePath == relativePath })
        self.availableRevisions = buildRevisionOptions(from: fileHistory, includeWorkingTree: true)

        if isDirty {
            targetRevision = .workingTree
            if let head = fileHistory.first {
                baseRevision = .commit(
                    hash: head.hash,
                    shortHash: head.shortHash,
                    label: head.displayVersionLabel,
                    historicalPath: head.historicalFilePath
                )
            } else {
                baseRevision = .empty
            }
        } else if fileHistory.count >= 2 {
            let newest = fileHistory[0]
            let prev = fileHistory[1]
            targetRevision = .commit(
                hash: newest.hash,
                shortHash: newest.shortHash,
                label: newest.displayVersionLabel,
                historicalPath: newest.historicalFilePath
            )
            baseRevision = .commit(
                hash: prev.hash,
                shortHash: prev.shortHash,
                label: prev.displayVersionLabel,
                historicalPath: prev.historicalFilePath
            )
        } else if let only = fileHistory.first {
            targetRevision = .commit(
                hash: only.hash,
                shortHash: only.shortHash,
                label: only.displayVersionLabel,
                historicalPath: only.historicalFilePath
            )
            baseRevision = .empty
        } else {
            baseRevision = .empty
            targetRevision = .workingTree
        }

        recomputeDiff()
    }

    private func rebuildRevisionsForSelectedDocument(_ relativePath: String, preserveCurrentSelection: Bool) {
        guard let root = repoRootURL else { return }
        let fileHistory = (try? GitService.commitHistory(repoRoot: root, forDocument: relativePath, limit: 150)) ?? []
        self.documentCommits = fileHistory
        let newOptions = buildRevisionOptions(from: fileHistory, includeWorkingTree: true)
        self.availableRevisions = newOptions

        if preserveCurrentSelection {
            if !newOptions.contains(baseRevision), let fallback = newOptions.dropFirst().first ?? newOptions.first {
                baseRevision = fallback
            }
            if !newOptions.contains(targetRevision), let fallback = newOptions.first {
                targetRevision = fallback
            }
        }
    }

    private func buildRevisionOptions(from commits: [GitCommitRecord], includeWorkingTree: Bool) -> [DocumentRevision] {
        var opts: [DocumentRevision] = []
        if includeWorkingTree {
            opts.append(.workingTree)
        }
        for c in commits {
            opts.append(.commit(
                hash: c.hash,
                shortHash: c.shortHash,
                label: c.displayVersionLabel,
                historicalPath: c.historicalFilePath
            ))
        }
        opts.append(.empty)
        return opts
    }

    public func swapRevisions() {
        let tmp = baseRevision
        baseRevision = targetRevision
        targetRevision = tmp
        recomputeDiff()
    }

    /// 当前选中文档在磁盘存在未提交修改，但用户当前对比视图停留在两个历史提交版本之间
    public var selectedDocumentHasHiddenWorkingChanges: Bool {
        guard let doc = selectedDocumentPath else { return false }
        guard baseRevision != .workingTree && targetRevision != .workingTree else { return false }
        return workingChanges.contains(where: { $0.relativePath == doc })
    }

    public func switchToLatestWorkingChanges() {
        guard let doc = selectedDocumentPath else { return }
        sidebarSection = .changes
        selectWorkingChangeDocument(doc)
    }

    // MARK: - Asynchronous Semantic Diff Execution

    public func recomputeDiff() {
        guard isGitRepository,
              let root = repoRootURL,
              let docPath = selectedDocumentPath,
              let docKind = SupportedDocumentKind.detect(forPath: docPath) else {
            diffPayload = .none
            return
        }

        diffTaskGeneration += 1
        let currentGen = diffTaskGeneration
        let baseRev = self.baseRevision
        let targetRev = self.targetRevision
        let modesSnapshot = self.sheetAlignmentModes
        let ext = (docPath as NSString).pathExtension.lowercased()

        diffPayload = .loading

        Task.detached(priority: .userInitiated) {
            do {
                let oldData = try GitService.readDocumentData(
                    repoRoot: root,
                    revision: baseRev,
                    currentRelativePath: docPath
                )
                let newData = try GitService.readDocumentData(
                    repoRoot: root,
                    revision: targetRev,
                    currentRelativePath: docPath
                )

                switch docKind {
                case .word:
                    let oldDoc = try DocxParser.parse(data: oldData)
                    let newDoc = try DocxParser.parse(data: newData)
                    let wordDiff = DocxDiffEngine.compare(old: oldDoc, new: newDoc)
                    await MainActor.run {
                        guard self.diffTaskGeneration == currentGen else { return }
                        self.cachedOldWorkbook = nil
                        self.cachedNewWorkbook = nil
                        self.diffPayload = .word(wordDiff)
                    }

                case .excel, .csv:
                    let oldWB = try SpreadsheetParser.parse(data: oldData, fileExtension: ext)
                    let newWB = try SpreadsheetParser.parse(data: newData, fileExtension: ext)
                    let wbDiff = SpreadsheetDiffEngine.compare(
                        old: oldWB,
                        new: newWB,
                        sheetModes: modesSnapshot
                    )
                    await MainActor.run {
                        guard self.diffTaskGeneration == currentGen else { return }
                        self.cachedOldWorkbook = oldWB
                        self.cachedNewWorkbook = newWB
                        if self.selectedSheetName == nil
                            || !wbDiff.sheets.contains(where: { $0.name == self.selectedSheetName }) {
                            self.selectedSheetName = wbDiff.sheets.first(where: { $0.sheetStatus != .unchanged })?.name
                                ?? wbDiff.sheets.first?.name
                        }
                        self.diffPayload = .spreadsheet(wbDiff)
                    }
                }
            } catch {
                await MainActor.run {
                    guard self.diffTaskGeneration == currentGen else { return }
                    self.diffPayload = .error(error.localizedDescription)
                }
            }
        }
    }

    public func updateSheetAlignmentMode(sheetName: String, mode: SpreadsheetAlignmentMode) {
        sheetAlignmentModes[sheetName] = mode
        if let oldWB = cachedOldWorkbook, let newWB = cachedNewWorkbook {
            let updated = SpreadsheetDiffEngine.compare(
                old: oldWB,
                new: newWB,
                sheetModes: sheetAlignmentModes
            )
            diffPayload = .spreadsheet(updated)
        } else {
            recomputeDiff()
        }
    }

    // MARK: - Commit, Tag, Rollback & Export Actions

    public var suggestedNextTag: String {
        GitService.suggestNextTag(existingTags: allTags)
    }

    public func performCommit() {
        guard let root = repoRootURL else { return }
        let paths = Array(selectedPathsToCommit).sorted()
        guard !paths.isEmpty else {
            errorAlertMessage = "请至少勾选一个需要提交的文档。"
            return
        }

        let summary = commitMessageInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let autoDefaultSummary: String = {
            if paths.count == 1 {
                let name = (paths[0] as NSString).lastPathComponent
                return "更新 \(name)"
            }
            return "更新 \(paths.count) 份文档"
        }()

        let finalMsg = summary.isEmpty ? autoDefaultSummary : summary
        let tagOpt = commitTagInput.trimmingCharacters(in: .whitespacesAndNewlines)

        do {
            _ = try GitService.commitDocuments(
                repoRoot: root,
                relativePaths: paths,
                message: finalMsg,
                tagName: tagOpt.isEmpty ? nil : tagOpt
            )
            let toastMsg = tagOpt.isEmpty
                ? "已提交新版本：\(finalMsg)"
                : "已提交版本并标记 🏷 \(tagOpt)"
            commitMessageInput = ""
            commitTagInput = ""
            selectedPathsToCommit.removeAll()
            refreshRepositoryState()
            if workingChanges.isEmpty, let latest = allCommits.first {
                sidebarSection = .history
                selectCommitInHistory(latest)
            }
            showToast(toastMsg)
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func saveTagOnCommit(_ commit: GitCommitRecord, tagName: String) {
        guard let root = repoRootURL else { return }
        do {
            try GitService.createOrUpdateTag(
                repoRoot: root,
                tagName: tagName,
                commitHash: commit.hash,
                note: commit.subject
            )
            tagDialogCommit = nil
            tagDialogInput = ""
            refreshRepositoryState()
            showToast("已为提交 \(commit.shortHash) 标记版本 🏷 \(tagName)")
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func removeTag(_ tagName: String) {
        guard let root = repoRootURL else { return }
        do {
            try GitService.deleteTag(repoRoot: root, tagName: tagName)
            refreshRepositoryState()
            showToast("已移除标签 \(tagName)")
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func executeRollback() {
        guard let root = repoRootURL,
              let docPath = selectedDocumentPath,
              let rev = rollbackConfirmRevision,
              case .commit(let hash, _, let label, let histPath) = rev else {
            rollbackConfirmRevision = nil
            return
        }

        do {
            try GitService.restoreDocumentToRevision(
                repoRoot: root,
                relativePath: docPath,
                commitHash: hash,
                historicalPath: histPath,
                backupUncommittedFirst: backupBeforeRollback
            )
            rollbackConfirmRevision = nil
            refreshRepositoryState(preferredDocName: docPath)
            showToast("已将文档恢复至版本：\(label)")
        } catch {
            rollbackConfirmRevision = nil
            errorAlertMessage = error.localizedDescription
        }
    }

    public func exportDocumentCopy(revision: DocumentRevision) {
        guard let root = repoRootURL, let docPath = selectedDocumentPath else { return }
        do {
            let data = try GitService.readDocumentData(
                repoRoot: root,
                revision: revision,
                currentRelativePath: docPath
            )
            guard !data.isEmpty else {
                errorAlertMessage = "所选版本中该文件为空或尚未创建，无法导出副本。"
                return
            }

            let fileName = (docPath as NSString).lastPathComponent
            let ext = (fileName as NSString).pathExtension
            let stem = (fileName as NSString).deletingPathExtension
            let suggested = ext.isEmpty
                ? "\(stem)_\(revision.exportSuffix)"
                : "\(stem)_\(revision.exportSuffix).\(ext)"

            let panel = NSSavePanel()
            panel.title = "无损导出历史版本原件副本"
            panel.nameFieldStringValue = suggested
            panel.canCreateDirectories = true

            if panel.runModal() == .OK, let dest = panel.url {
                try data.write(to: dest, options: .atomic)
                showToast("已无损导出副本：\(dest.lastPathComponent)")
            }
        } catch {
            errorAlertMessage = error.localizedDescription
        }
    }

    public func exportHTMLDiffReport() {
        guard let docPath = selectedDocumentPath else { return }
        let fileName = (docPath as NSString).lastPathComponent
        let stem = (fileName as NSString).deletingPathExtension

        let htmlContent: String
        switch diffPayload {
        case .word(let wDiff):
            htmlContent = HTMLReportExporter.exportWordReport(
                fileName: fileName,
                baseLabel: baseRevision.displayTitle,
                targetLabel: targetRevision.displayTitle,
                diff: wDiff,
                onlyChanges: onlyShowChanges
            )
        case .spreadsheet(let sDiff):
            htmlContent = HTMLReportExporter.exportSpreadsheetReport(
                fileName: fileName,
                baseLabel: baseRevision.displayTitle,
                targetLabel: targetRevision.displayTitle,
                diff: sDiff,
                onlyChanges: onlyShowChanges
            )
        default:
            return
        }

        let panel = NSSavePanel()
        panel.title = "导出 HTML 可视化差异对比报告"
        panel.nameFieldStringValue = "\(stem)_差异对比_\(baseRevision.exportSuffix)_vs_\(targetRevision.exportSuffix).html"
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let dest = panel.url {
            do {
                try htmlContent.write(to: dest, atomically: true, encoding: .utf8)
                NSWorkspace.shared.open(dest)
                showToast("已导出并打开 HTML 差异审阅报告")
            } catch {
                errorAlertMessage = error.localizedDescription
            }
        }
    }

    public func openCurrentDocumentInExternalEditor() {
        guard let root = repoRootURL, let docPath = selectedDocumentPath else { return }
        let url = root.appendingPathComponent(docPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            errorAlertMessage = "当前工作区中该文件不存在（可能已被删除），可先回退或导出历史副本。"
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func revealCurrentDocumentInFinder() {
        guard let root = repoRootURL, let docPath = selectedDocumentPath else { return }
        let url = root.appendingPathComponent(docPath)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([root])
        }
    }

    // MARK: - FSEvents + Disk Fingerprint Live Refresh & Auto-Snapshot

    private func startWatching(directory: URL) {
        watcher?.stop()
        watcher = SnapshotWatcher(directoryURL: directory, debounceInterval: 0.8) { [weak self] settledPaths in
            Task { @MainActor in
                self?.handleExternalDiskChanges(hintPaths: settledPaths)
            }
        }
    }

    public func pollDiskChangesIfNeeded() {
        guard isGitRepository, let root = repoRootURL else { return }
        let currentFingerprints = captureDiskFingerprints(in: root)
        guard currentFingerprints != lastKnownDiskFingerprints else { return }

        var changedPaths: [String] = []
        let allKeys = Set(lastKnownDiskFingerprints.keys).union(currentFingerprints.keys)
        for path in allKeys where lastKnownDiskFingerprints[path] != currentFingerprints[path] {
            changedPaths.append(path)
        }
        lastKnownDiskFingerprints = currentFingerprints
        handleExternalDiskChanges(hintPaths: changedPaths.sorted(), fingerprintsAlreadyUpdated: true)
    }

    private func captureDiskFingerprints(in root: URL) -> [String: DiskFileFingerprint] {
        let docs = GitService.scanNonRepoDocuments(in: root)
        let fm = FileManager.default
        var map: [String: DiskFileFingerprint] = [:]
        map.reserveCapacity(docs.count)
        for rel in docs {
            let fullPath = root.appendingPathComponent(rel).path
            if let attrs = try? fm.attributesOfItem(atPath: fullPath) {
                let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                map[rel] = DiskFileFingerprint(modificationTimeInterval: mtime, fileSize: size)
            }
        }
        return map
    }

    private func handleExternalDiskChanges(hintPaths: [String], fingerprintsAlreadyUpdated: Bool = false) {
        guard isGitRepository, let root = repoRootURL else { return }

        var changedPaths = hintPaths
        if !fingerprintsAlreadyUpdated {
            let latest = captureDiskFingerprints(in: root)
            if latest != lastKnownDiskFingerprints {
                let allKeys = Set(lastKnownDiskFingerprints.keys).union(latest.keys)
                let diffKeys = allKeys.filter { lastKnownDiskFingerprints[$0] != latest[$0] }
                if !diffKeys.isEmpty {
                    changedPaths = Array(Set(changedPaths).union(diffKeys)).sorted()
                }
                lastKnownDiskFingerprints = latest
            }
        }

        if autoSnapshotEnabled {
            let currentDirty = (try? GitService.workingTreeChanges(repoRoot: root)) ?? []
            let dirtySet = Set(currentDirty.map(\.relativePath))
            let candidates = changedPaths.isEmpty ? Array(dirtySet) : changedPaths
            let autoTargets = candidates.filter { dirtySet.contains($0) }

            if !autoTargets.isEmpty {
                let label: String
                if autoTargets.count == 1 {
                    label = "[自动快照] 保存 \((autoTargets[0] as NSString).lastPathComponent)"
                } else {
                    label = "[自动快照] 保存 \(autoTargets.count) 份文档"
                }
                if (try? GitService.commitDocuments(repoRoot: root, relativePaths: autoTargets, message: label)) != nil {
                    lastKnownDiskFingerprints = captureDiskFingerprints(in: root)
                    refreshRepositoryState()
                    showToast(label)
                    return
                }
            }
        }

        // 手动提交模式下：若外部刚保存了当前选中的文档（或刚保存了唯一一份文档），自动聚焦到最新工作区对比并刷新
        let currentDirty = (try? GitService.workingTreeChanges(repoRoot: root)) ?? []
        let dirtySet = Set(currentDirty.map(\.relativePath))
        let actuallyDirtySaved = changedPaths.filter { dirtySet.contains($0) }

        if let active = selectedDocumentPath, actuallyDirtySaved.contains(active) {
            refreshRepositoryState(preferredDocName: active)
            let name = (active as NSString).lastPathComponent
            showToast("检测到「\(name)」已保存新修改，已自动刷新对比")
        } else if actuallyDirtySaved.count == 1 {
            let saved = actuallyDirtySaved[0]
            refreshRepositoryState(preferredDocName: saved)
            let name = (saved as NSString).lastPathComponent
            showToast("检测到「\(name)」已保存新修改，已自动切换并刷新对比")
        } else {
            refreshRepositoryState()
        }
    }

    // MARK: - Preferences & Toast

    private func recordRecentFolder(_ url: URL) {
        let path = url.path
        UserDefaults.standard.set(path, forKey: lastOpenedFolderKey)
        var list = recentFolders.filter { $0 != path }
        list.insert(path, at: 0)
        if list.count > 10 {
            list = Array(list.prefix(10))
        }
        recentFolders = list
        UserDefaults.standard.set(list, forKey: recentFoldersDefaultsKey)
    }

    private func autoSnapshotKey(for root: URL) -> String {
        "DocTrack.AutoSnapshot.\(root.path)"
    }

    private func loadAutoSnapshotPreference(for root: URL) {
        autoSnapshotEnabled = UserDefaults.standard.bool(forKey: autoSnapshotKey(for: root))
    }

    private func persistAutoSnapshotPreference() {
        guard let root = repoRootURL else { return }
        UserDefaults.standard.set(autoSnapshotEnabled, forKey: autoSnapshotKey(for: root))
    }

    public func showToast(_ message: String) {
        statusBannerMessage = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self.statusBannerMessage == message {
                self.statusBannerMessage = nil
            }
        }
    }
}
