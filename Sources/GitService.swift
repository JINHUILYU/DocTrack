import Foundation

public enum SupportedDocumentKind: String, Equatable, Sendable {
    case word
    case excel
    case csv

    public var badgeTitle: String {
        switch self {
        case .word: return "DOCX"
        case .excel: return "XLSX"
        case .csv: return "CSV"
        }
    }

    public static func detect(forPath path: String) -> SupportedDocumentKind? {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "docx":
            return .word
        case "xlsx", "xlsm":
            return .excel
        case "csv", "tsv":
            return .csv
        default:
            return nil
        }
    }
}

public enum FileChangeKind: String, Equatable, Sendable {
    case added = "新增"
    case modified = "修改"
    case deleted = "删除"
    case renamed = "重命名"

    public var shortCode: String {
        switch self {
        case .added: return "A"
        case .modified: return "M"
        case .deleted: return "D"
        case .renamed: return "R"
        }
    }
}

public struct WorkingFileChange: Equatable, Identifiable, Hashable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let oldRelativePath: String?
    public let kind: FileChangeKind
    public let docKind: SupportedDocumentKind

    public var fileName: String {
        (relativePath as NSString).lastPathComponent
    }
}

public struct GitCommitRecord: Equatable, Identifiable, Hashable, Sendable {
    public var id: String { hash }
    public let hash: String
    public let shortHash: String
    public let author: String
    public let isoDate: String
    public let date: Date?
    public let subject: String
    public let body: String
    public let tags: [String]
    /// 单文档历史查询（`git log --follow`）下，该提交时刻对应的文件相对路径
    public let historicalFilePath: String?

    public var isAutoSnapshot: Bool {
        subject.hasPrefix("[自动快照]") || subject.hasPrefix("自动快照：")
    }

    public var displayVersionLabel: String {
        if let firstTag = tags.first {
            return "🏷 \(firstTag) · \(subject)"
        }
        return "\(shortHash) · \(subject)"
    }

    public var formattedDate: String {
        guard let d = date else { return isoDate }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_CN")
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        return fmt.string(from: d)
    }
}

public enum DocumentRevision: Equatable, Hashable, Sendable {
    case empty
    case workingTree
    case commit(hash: String, shortHash: String, label: String, historicalPath: String?)

    public var displayTitle: String {
        switch self {
        case .empty:
            return "（空白基准 / 文件创建前）"
        case .workingTree:
            return "当前工作区（未提交最新文件）"
        case .commit(_, _, let label, _):
            return label
        }
    }

    public var exportSuffix: String {
        switch self {
        case .empty:
            return "empty"
        case .workingTree:
            return "working"
        case .commit(_, let shortHash, let label, _):
            // 若 label 中带标签如 "🏷 v1.0 · ..."，提取标签名作为导出后缀
            if label.hasPrefix("🏷 ") {
                let dropped = label.dropFirst(2)
                if let sep = dropped.range(of: " · ") {
                    let tag = String(dropped[..<sep.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let safeTag = tag.replacingOccurrences(of: "/", with: "_")
                    if !safeTag.isEmpty { return safeTag }
                }
            }
            return shortHash
        }
    }
}

public enum GitServiceError: LocalizedError {
    case gitNotFound
    case commandFailed(command: String, stderr: String, code: Int32)
    case invalidTagName(String)

    public var errorDescription: String? {
        switch self {
        case .gitNotFound:
            return "系统中未检测到 git 可执行文件，请先安装 Xcode Command Line Tools。"
        case .commandFailed(_, let stderr, let code):
            let clean = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? "Git 操作失败（退出码 \(code)）" : clean
        case .invalidTagName(let name):
            return "版本标签名“\(name)”包含非法字符（建议使用如 v1.0、v2、2026-评审版 等不含空格的标识）。"
        }
    }
}

/// 基于系统标准 Git 的无损文档版本管理服务（并发排空管道防死锁、原生支持中文路径 NFC 归一化）
public enum GitService {

    private static let gitExecutableURL: URL? = {
        let candidates = [
            "/opt/homebrew/bin/git",
            "/usr/local/bin/git",
            "/usr/bin/git"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }()

    private static let defaultIgnoreEntries: [String] = [
        ".DS_Store",
        "~$*",
        ".~lock.*",
        "*.tmp",
        "Word Work File*"
    ]

    // MARK: - Office Temporary File Filtering

    public static func isTemporaryOrIgnoredPath(_ relativePath: String) -> Bool {
        let norm = relativePath.precomposedStringWithCanonicalMapping
        if norm.isEmpty || norm == ".git" || norm.hasPrefix(".git/") || norm.contains("/.git/") {
            return true
        }
        let fileName = (norm as NSString).lastPathComponent
        if fileName.hasPrefix("~$")
            || fileName.hasPrefix(".~lock.")
            || fileName.hasPrefix("Word Work File")
            || fileName == ".DS_Store"
            || fileName.lowercased().hasSuffix(".tmp") {
            return true
        }
        return false
    }

    public static func isSupportedDocument(_ relativePath: String) -> Bool {
        guard !isTemporaryOrIgnoredPath(relativePath) else { return false }
        return SupportedDocumentKind.detect(forPath: relativePath) != nil
    }

    // MARK: - Repository Detection & Initialization

    public static func detectRepository(at folderURL: URL) -> (isRepo: Bool, rootURL: URL?, currentBranch: String?) {
        guard let out = try? runGitText(["rev-parse", "--show-toplevel"], cwd: folderURL) else {
            return (false, nil, nil)
        }
        let rootPath = out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rootPath.isEmpty else {
            return (false, nil, nil)
        }
        let rootURL = URL(fileURLWithPath: rootPath).standardizedFileURL
        let branch = (try? runGitText([" symbolic-ref".trimmingCharacters(in: .whitespaces), "--short", "HEAD"], cwd: rootURL))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (true, rootURL, branch?.isEmpty == false ? branch : "HEAD")
    }

    public static func initializeRepository(at folderURL: URL) throws {
        _ = try runGit(["init"], cwd: folderURL)
        try ensureOfficeGitIgnore(at: folderURL)
    }

    public static func ensureOfficeGitIgnore(at repoRoot: URL) throws {
        let ignoreURL = repoRoot.appendingPathComponent(".gitignore")
        var existingContent = (try? String(contentsOf: ignoreURL, encoding: .utf8)) ?? ""
        let existingLines = Set(
            existingContent
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        )
        var missing: [String] = []
        for pattern in defaultIgnoreEntries where !existingLines.contains(pattern) {
            missing.append(pattern)
        }
        guard !missing.isEmpty else { return }

        if !existingContent.isEmpty && !existingContent.hasSuffix("\n") {
            existingContent.append("\n")
        }
        if existingContent.isEmpty {
            existingContent.append("# Office 临时锁文件与系统元数据\n")
        }
        existingContent.append(missing.joined(separator: "\n"))
        existingContent.append("\n")
        try existingContent.write(to: ignoreURL, atomically: true, encoding: .utf8)
    }

    public static func hasCommits(repoRoot: URL) -> Bool {
        (try? runGit(["rev-parse", "--verify", "HEAD"], cwd: repoRoot)) != nil
    }

    // MARK: - Working Tree & Document Enumeration

    public static func scanNonRepoDocuments(in folderURL: URL) -> [String] {
        let fm = FileManager.default
        let basePath = folderURL.standardizedFileURL.path
        guard let enumerator = fm.enumerator(
            at: folderURL.standardizedFileURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var results: [String] = []
        for case let fileURL as URL in enumerator {
            let full = fileURL.standardizedFileURL.path
            var rel = full.hasPrefix(basePath + "/")
                ? String(full.dropFirst(basePath.count + 1))
                : fileURL.lastPathComponent
            rel = rel.precomposedStringWithCanonicalMapping
            if isSupportedDocument(rel) {
                results.append(rel)
            }
        }
        return results.sorted()
    }

    public static func workingTreeChanges(repoRoot: URL) throws -> [WorkingFileChange] {
        let data = try runGit(["status", "--porcelain=v1", "-z", "-uall"], cwd: repoRoot)
        let tokens = splitNulStrings(data)

        var changes: [WorkingFileChange] = []
        var i = 0
        while i < tokens.count {
            let entry = tokens[i]
            guard entry.count >= 4 else {
                i += 1
                continue
            }
            let x = entry[entry.startIndex]
            let y = entry[entry.index(after: entry.startIndex)]
            let pathPart = String(entry.dropFirst(3)).precomposedStringWithCanonicalMapping

            if x == "R" || x == "C" {
                // porcelain -z 下 R/C 后紧跟原路径作为下一个 NUL 字段
                let oldPath = (i + 1 < tokens.count)
                    ? tokens[i + 1].precomposedStringWithCanonicalMapping
                    : nil
                i += 2
                if let docKind = SupportedDocumentKind.detect(forPath: pathPart),
                   !isTemporaryOrIgnoredPath(pathPart) {
                    changes.append(WorkingFileChange(
                        relativePath: pathPart,
                        oldRelativePath: oldPath,
                        kind: .renamed,
                        docKind: docKind
                    ))
                }
                continue
            }

            i += 1
            guard let docKind = SupportedDocumentKind.detect(forPath: pathPart),
                  !isTemporaryOrIgnoredPath(pathPart) else {
                continue
            }

            let kind: FileChangeKind
            if x == "?" || x == "A" || y == "A" {
                kind = .added
            } else if x == "D" || y == "D" {
                kind = .deleted
            } else {
                kind = .modified
            }
            changes.append(WorkingFileChange(
                relativePath: pathPart,
                oldRelativePath: nil,
                kind: kind,
                docKind: docKind
            ))
        }

        return changes.sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
    }

    public static func allWorkspaceDocuments(repoRoot: URL) throws -> [String] {
        var docSet = Set<String>()
        if let trackedData = try? runGit(["ls-files", "-z"], cwd: repoRoot) {
            for path in splitNulStrings(trackedData) {
                let norm = path.precomposedStringWithCanonicalMapping
                if isSupportedDocument(norm) {
                    docSet.insert(norm)
                }
            }
        }
        for diskDoc in scanNonRepoDocuments(in: repoRoot) {
            docSet.insert(diskDoc)
        }
        return docSet.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Commit & Tag History

    public static func commitHistory(
        repoRoot: URL,
        forDocument relativePath: String? = nil,
        limit: Int = 250
    ) throws -> [GitCommitRecord] {
        guard hasCommits(repoRoot: repoRoot) else { return [] }

        // 使用 %x1e (RS) 分隔记录，%x1f (US) 分隔字段
        let format = "%x1e%H%x1f%h%x1f%an%x1f%aI%x1f%D%x1f%s%x1f%b"
        var args = ["log", "-n", "\(limit)", "--format=\(format)"]

        if let docPath = relativePath {
            args.append(contentsOf: ["--follow", "--name-only", "--", docPath])
        }

        let raw = try runGitText(args, cwd: repoRoot)
        let isoParser = ISO8601DateFormatter()
        isoParser.formatOptions = [.withInternetDateTime]

        var records: [GitCommitRecord] = []
        let rawRecords = raw.split(separator: "\u{001E}", omittingEmptySubsequences: true)

        for rec in rawRecords {
            let fields = rec.components(separatedBy: "\u{001F}")
            guard fields.count >= 6 else { continue }

            let hash = fields[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let shortHash = fields[1].trimmingCharacters(in: .whitespacesAndNewlines)
            let author = fields[2].trimmingCharacters(in: .whitespacesAndNewlines)
            let isoDate = fields[3].trimmingCharacters(in: .whitespacesAndNewlines)
            let refNames = fields[4].trimmingCharacters(in: .whitespacesAndNewlines)
            let subject = fields[5].trimmingCharacters(in: .whitespacesAndNewlines)

            var body = ""
            var historicalPath: String? = relativePath

            if fields.count >= 7 {
                let tail = fields[6]
                if relativePath != nil {
                    // --name-only 会在正文末尾输出当时的历史路径
                    let lines = tail
                        .components(separatedBy: .newlines)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    if let lastIdx = lines.lastIndex(where: { !$0.isEmpty }),
                       SupportedDocumentKind.detect(forPath: lines[lastIdx]) != nil {
                        historicalPath = lines[lastIdx].precomposedStringWithCanonicalMapping
                        let bodyLines = lines[..<lastIdx]
                        body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    } else {
                        body = tail.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                } else {
                    body = tail.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            let tags = parseTagsFromDecorations(refNames)
            let parsedDate = isoParser.date(from: isoDate)

            records.append(GitCommitRecord(
                hash: hash,
                shortHash: shortHash,
                author: author,
                isoDate: isoDate,
                date: parsedDate,
                subject: subject,
                body: body,
                tags: tags,
                historicalFilePath: historicalPath
            ))
        }

        return records
    }

    public static func changedDocuments(repoRoot: URL, inCommit commitHash: String) throws -> [WorkingFileChange] {
        let data = try runGit(
            ["diff-tree", "--root", "-r", "--no-commit-id", "--name-status", "-M", "-z", commitHash],
            cwd: repoRoot
        )
        let tokens = splitNulStrings(data)
        var list: [WorkingFileChange] = []
        var i = 0

        while i < tokens.count {
            let statusToken = tokens[i]
            guard let statusChar = statusToken.first else {
                i += 1
                continue
            }
            if statusChar == "R" || statusChar == "C" {
                guard i + 2 < tokens.count else { break }
                let oldPath = tokens[i + 1].precomposedStringWithCanonicalMapping
                let newPath = tokens[i + 2].precomposedStringWithCanonicalMapping
                i += 3
                if let dk = SupportedDocumentKind.detect(forPath: newPath),
                   !isTemporaryOrIgnoredPath(newPath) {
                    list.append(WorkingFileChange(
                        relativePath: newPath,
                        oldRelativePath: oldPath,
                        kind: .renamed,
                        docKind: dk
                    ))
                }
            } else {
                guard i + 1 < tokens.count else { break }
                let path = tokens[i + 1].precomposedStringWithCanonicalMapping
                i += 2
                guard let dk = SupportedDocumentKind.detect(forPath: path),
                      !isTemporaryOrIgnoredPath(path) else {
                    continue
                }
                let kind: FileChangeKind
                switch statusChar {
                case "A": kind = .added
                case "D": kind = .deleted
                default: kind = .modified
                }
                list.append(WorkingFileChange(
                    relativePath: path,
                    oldRelativePath: nil,
                    kind: kind,
                    docKind: dk
                ))
            }
        }

        return list
    }

    public static func parentCommit(repoRoot: URL, of commitHash: String) -> GitCommitRecord? {
        guard let parentHash = (try? runGitText(["rev-parse", "--verify", "\(commitHash)^"], cwd: repoRoot))?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !parentHash.isEmpty else {
            return nil
        }
        let format = "%H%x1f%h%x1f%an%x1f%aI%x1f%D%x1f%s"
        guard let info = try? runGitText(["show", "-s", "--format=\(format)", parentHash], cwd: repoRoot) else {
            return nil
        }
        let fields = info.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{001F}")
        guard fields.count >= 6 else { return nil }
        return GitCommitRecord(
            hash: fields[0],
            shortHash: fields[1],
            author: fields[2],
            isoDate: fields[3],
            date: nil,
            subject: fields[5],
            body: "",
            tags: parseTagsFromDecorations(fields[4]),
            historicalFilePath: nil
        )
    }

    public static func listAllTags(repoRoot: URL) -> [String] {
        guard let out = try? runGitText(["tag", "--sort=-creatordate"], cwd: repoRoot) else {
            return []
        }
        return out
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public static func suggestNextTag(existingTags: [String]) -> String {
        guard let latest = existingTags.first else {
            return "v1.0"
        }
        // 识别如 v1 -> v2，v1.0 -> v1.1，v2.3.4 -> v2.3.5
        let hasV = latest.hasPrefix("v") || latest.hasPrefix("V")
        let prefix = hasV ? String(latest.first!) : ""
        let core = hasV ? String(latest.dropFirst()) : latest
        let parts = core.split(separator: ".")
        if let lastPart = parts.last, let num = Int(lastPart) {
            var newParts = parts.dropLast().map(String.init)
            newParts.append(String(num + 1))
            return prefix + newParts.joined(separator: ".")
        }
        return "v1.0"
    }

    // MARK: - Reading Historical Document Binary Losslessly

    public static func readDocumentData(
        repoRoot: URL,
        revision: DocumentRevision,
        currentRelativePath: String
    ) throws -> Data {
        switch revision {
        case .empty:
            return Data()
        case .workingTree:
            let fileURL = repoRoot.appendingPathComponent(currentRelativePath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return Data()
            }
            return try Data(contentsOf: fileURL)
        case .commit(let hash, _, _, let historicalPath):
            let targetPath = historicalPath ?? currentRelativePath
            if let blob = try? runGit(["cat-file", "-p", "\(hash):\(targetPath)"], cwd: repoRoot) {
                return blob
            }
            if historicalPath != nil,
               let fallbackBlob = try? runGit(["cat-file", "-p", "\(hash):\(currentRelativePath)"], cwd: repoRoot) {
                return fallbackBlob
            }
            // 该提交中此文件尚未创建或已被删除
            return Data()
        }
    }

    // MARK: - Commit, Tag, Restore & Export Operations

    @discardableResult
    public static func commitDocuments(
        repoRoot: URL,
        relativePaths: [String],
        message: String,
        tagName: String? = nil
    ) throws -> String {
        let cleanMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveMessage = cleanMessage.isEmpty ? "更新文档版本" : cleanMessage

        if let tag = tagName?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            try validateTagName(tag)
        }

        // 确保忽略临时锁文件
        try? ensureOfficeGitIgnore(at: repoRoot)

        if relativePaths.isEmpty {
            // 提交所有受支持文档变更
            let currentChanges = try workingTreeChanges(repoRoot: repoRoot)
            let pathsToStage = currentChanges.flatMap { change -> [String] in
                if let old = change.oldRelativePath {
                    return [old, change.relativePath]
                }
                return [change.relativePath]
            }
            guard !pathsToStage.isEmpty else {
                throw GitServiceError.commandFailed(command: "git commit", stderr: "当前没有可提交的 Word/Excel 文档变更。", code: 1)
            }
            _ = try runGit(["add", "-A", "--"] + pathsToStage, cwd: repoRoot)
        } else {
            _ = try runGit(["add", "-A", "--"] + relativePaths, cwd: repoRoot)
        }

        let authPrefix = fallbackIdentityArgsIfNeeded(repoRoot: repoRoot)
        _ = try runGit(authPrefix + ["commit", "-m", effectiveMessage], cwd: repoRoot)

        let headHash = try runGitText(["rev-parse", "HEAD"], cwd: repoRoot)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let tag = tagName?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            _ = try runGit(authPrefix + ["tag", "-f", "-a", tag, headHash, "-m", effectiveMessage], cwd: repoRoot)
        }

        return headHash
    }

    public static func createOrUpdateTag(
        repoRoot: URL,
        tagName: String,
        commitHash: String,
        note: String? = nil
    ) throws {
        let clean = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        try validateTagName(clean)
        let authPrefix = fallbackIdentityArgsIfNeeded(repoRoot: repoRoot)
        let msg = (note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? note!.trimmingCharacters(in: .whitespacesAndNewlines)
            : "标记版本 \(clean)"
        _ = try runGit(authPrefix + ["tag", "-f", "-a", clean, commitHash, "-m", msg], cwd: repoRoot)
    }

    public static func deleteTag(repoRoot: URL, tagName: String) throws {
        let clean = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        _ = try runGit(["tag", "-d", clean], cwd: repoRoot)
    }

    public static func restoreDocumentToRevision(
        repoRoot: URL,
        relativePath: String,
        commitHash: String,
        historicalPath: String?,
        backupUncommittedFirst: Bool
    ) throws {
        if backupUncommittedFirst {
            let dirty = (try? workingTreeChanges(repoRoot: repoRoot)) ?? []
            if dirty.contains(where: { $0.relativePath == relativePath }) {
                let fileName = (relativePath as NSString).lastPathComponent
                _ = try? commitDocuments(
                    repoRoot: repoRoot,
                    relativePaths: [relativePath],
                    message: "[自动快照] 回退前备份 \(fileName)"
                )
            }
        }

        let targetPath = historicalPath ?? relativePath
        let historicalData = try runGit(["cat-file", "-p", "\(commitHash):\(targetPath)"], cwd: repoRoot)
        let destURL = repoRoot.appendingPathComponent(relativePath)
        let parentDir = destURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        try historicalData.write(to: destURL, options: [.atomic])
    }

    // MARK: - Low-Level Process Execution (Pipe-Safe, Non-Deadlocking)

    public static func runGitText(_ args: [String], cwd: URL) throws -> String {
        let data = try runGit(args, cwd: cwd)
        return String(decoding: data, as: UTF8.self)
    }

    public static func runGit(_ args: [String], cwd: URL) throws -> Data {
        guard let gitURL = gitExecutableURL else {
            throw GitServiceError.gitNotFound
        }

        let proc = Process()
        proc.executableURL = gitURL
        proc.currentDirectoryURL = cwd
        proc.arguments = ["-c", "core.quotepath=false", "-c", "core.precomposeUnicode=true"] + args

        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "en_US.UTF-8"
        env["GIT_TERMINAL_PROMPT"] = "0"
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        try proc.run()

        // 并发读取 stdout 与 stderr 管道，彻底避免大二进制文档 (>64KB) 填满管道导致 waitUntilExit 死锁
        let outBox = LockedDataBox()
        let errBox = LockedDataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = outPipe.fileHandleForReading.readDataToEndOfFile()
            outBox.set(d)
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let d = errPipe.fileHandleForReading.readDataToEndOfFile()
            errBox.set(d)
            group.leave()
        }

        group.wait()
        proc.waitUntilExit()

        let outData = outBox.get()
        let errData = errBox.get()

        guard proc.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self)
            throw GitServiceError.commandFailed(
                command: "git " + args.joined(separator: " "),
                stderr: errText,
                code: proc.terminationStatus
            )
        }
        return outData
    }

    private static func fallbackIdentityArgsIfNeeded(repoRoot: URL) -> [String] {
        let existingName = (try? runGitText(["config", "user.name"], cwd: repoRoot))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let existingEmail = (try? runGitText(["config", "user.email"], cwd: repoRoot))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !existingName.isEmpty && !existingEmail.isEmpty {
            return []
        }
        let sysFull = NSFullUserName().isEmpty ? NSUserName() : NSFullUserName()
        let name = existingName.isEmpty ? (sysFull.isEmpty ? "DocTrack User" : sysFull) : existingName
        let userSlug = NSUserName().isEmpty ? "user" : NSUserName()
        let email = existingEmail.isEmpty ? "\(userSlug)@doctrack.local" : existingEmail
        return ["-c", "user.name=\(name)", "-c", "user.email=\(email)"]
    }

    private static func validateTagName(_ tag: String) throws {
        let invalidChars = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "~^:?*[\\"))
        if tag.isEmpty
            || tag.unicodeScalars.contains(where: { invalidChars.contains($0) })
            || tag.contains("..")
            || tag.hasPrefix("-")
            || tag.hasSuffix(".")
            || tag.hasSuffix(".lock") {
            throw GitServiceError.invalidTagName(tag)
        }
    }

    private static func parseTagsFromDecorations(_ decoration: String) -> [String] {
        guard !decoration.isEmpty else { return [] }
        var tags: [String] = []
        for piece in decoration.split(separator: ",") {
            let trimmed = piece.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("tag: ") {
                let tag = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if !tag.isEmpty {
                    tags.append(tag)
                }
            }
        }
        return tags
    }

    private static func splitNulStrings(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return data.split(separator: 0, omittingEmptySubsequences: true).map { slice in
            String(decoding: slice, as: UTF8.self)
        }
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()

    func set(_ data: Data) {
        lock.lock()
        storage = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}
