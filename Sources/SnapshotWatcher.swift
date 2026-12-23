import Foundation
import CoreServices

/// 基于 macOS FSEvents 的文档目录实时变更监听器（兼容 APFS `/System/Volumes/Data` 路径前缀、NFD 中文归一化及 Word/Excel 原子替换保存）
public final class SnapshotWatcher {
    private var streamRef: FSEventStreamRef?
    private let normalizedRootPath: String
    private let rawRootPath: String
    private let debounceInterval: TimeInterval
    private let onDocumentsSettled: ([String]) -> Void

    private var pendingRelativePaths = Set<String>()
    private var pendingFullRescan = false
    private var debounceWorkItem: DispatchWorkItem?
    private let queue = DispatchQueue(label: "com.doctrack.fsevents", qos: .utility)

    public init(
        directoryURL: URL,
        debounceInterval: TimeInterval = 0.8,
        onDocumentsSettled: @escaping ([String]) -> Void
    ) {
        let std = directoryURL.resolvingSymlinksInPath().path
        self.rawRootPath = std
        self.normalizedRootPath = Self.normalizeCanonicalPath(std)
        self.debounceInterval = debounceInterval
        self.onDocumentsSettled = onDocumentsSettled
        startStream()
    }

    deinit {
        stop()
    }

    public func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let stream = streamRef {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            streamRef = nil
        }
    }

    /// 归一化 macOS FSEvents 路径：剥离 APFS 数据卷 `/System/Volumes/Data` 前缀、折叠尾部斜杠并统一为 NFC 中文编码。
    public static func normalizeCanonicalPath(_ rawPath: String) -> String {
        var p = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        let dataVolPrefix = "/System/Volumes/Data/"
        if p.hasPrefix(dataVolPrefix) {
            let candidate = "/" + String(p.dropFirst(dataVolPrefix.count))
            p = candidate
        } else if p == "/System/Volumes/Data" {
            p = "/"
        }
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p.precomposedStringWithCanonicalMapping
    }

    public static func extractRelativeDocumentPath(eventPath: String, normalizedRoot: String) -> (relativePath: String?, isRootDirectoryEvent: Bool) {
        let normEvent = normalizeCanonicalPath(eventPath)
        if normEvent == normalizedRoot {
            return (nil, true)
        }
        let prefix = normalizedRoot == "/" ? "/" : (normalizedRoot + "/")
        guard normEvent.hasPrefix(prefix) else {
            return (nil, false)
        }
        let rel = String(normEvent.dropFirst(prefix.count)).precomposedStringWithCanonicalMapping
        if rel.isEmpty {
            return (nil, true)
        }
        if GitService.isTemporaryOrIgnoredPath(rel) {
            return (nil, false)
        }
        if GitService.isSupportedDocument(rel) {
            return (rel, false)
        }
        // 子目录级原子重命名事件也触发一次目录扫描
        return (nil, true)
    }

    private func startStream() {
        let pathsToWatch = [rawRootPath] as CFArray
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { (
            _,
            clientCallBackInfo,
            numEvents,
            eventPaths,
            _,
            _
        ) in
            guard let info = clientCallBackInfo else { return }
            let watcher = Unmanaged<SnapshotWatcher>.fromOpaque(info).takeUnretainedValue()
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            if let paths = cfArray as? [String] {
                watcher.handleRawEventPaths(paths)
            } else {
                var extracted: [String] = []
                extracted.reserveCapacity(numEvents)
                for idx in 0..<numEvents {
                    if let ptr = CFArrayGetValueAtIndex(cfArray, idx) {
                        let str = Unmanaged<CFString>.fromOpaque(ptr).takeUnretainedValue() as String
                        extracted.append(str)
                    }
                }
                watcher.handleRawEventPaths(extracted)
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            pathsToWatch,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            flags
        ) else {
            return
        }

        self.streamRef = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func handleRawEventPaths(_ rawPaths: [String]) {
        var matchedAny = false

        for raw in rawPaths {
            let parsed = Self.extractRelativeDocumentPath(
                eventPath: raw,
                normalizedRoot: normalizedRootPath
            )
            if let rel = parsed.relativePath {
                pendingRelativePaths.insert(rel)
                matchedAny = true
            } else if parsed.isRootDirectoryEvent {
                pendingFullRescan = true
                matchedAny = true
            }
        }

        guard matchedAny else { return }

        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            var paths = Array(self.pendingRelativePaths)
            let needRescan = self.pendingFullRescan
            self.pendingRelativePaths.removeAll()
            self.pendingFullRescan = false

            if needRescan && paths.isEmpty {
                paths = GitService.scanNonRepoDocuments(in: URL(fileURLWithPath: self.rawRootPath))
            } else {
                paths.sort()
            }

            DispatchQueue.main.async {
                self.onDocumentsSettled(paths)
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }
}
