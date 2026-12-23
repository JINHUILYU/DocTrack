import Foundation
import CoreServices

/// 基于 macOS FSEvents 的文档目录实时变更与保存自动快照监听器（自动过滤 Office 临时锁文件并做防抖合并）
public final class SnapshotWatcher {
    private var streamRef: FSEventStreamRef?
    private let watchedRootPath: String
    private let debounceInterval: TimeInterval
    private let onDocumentsSettled: ([String]) -> Void

    private var pendingRelativePaths = Set<String>()
    private var debounceWorkItem: DispatchWorkItem?
    private let queue = DispatchQueue(label: "com.doctrack.fsevents", qos: .utility)

    public init(
        directoryURL: URL,
        debounceInterval: TimeInterval = 2.0,
        onDocumentsSettled: @escaping ([String]) -> Void
    ) {
        self.watchedRootPath = directoryURL.standardizedFileURL.path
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

    private func startStream() {
        let pathsToWatch = [watchedRootPath] as CFArray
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
            guard let cfArray = unsafeBitCast(eventPaths, to: CFArray?.self) else { return }
            var paths: [String] = []
            paths.reserveCapacity(numEvents)
            for idx in 0..<numEvents {
                if let ptr = CFArrayGetValueAtIndex(cfArray, idx) {
                    let cfStr = unsafeBitCast(ptr, to: CFString.self)
                    paths.append(cfStr as String)
                }
            }
            watcher.handleRawEventPaths(paths)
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
            0.5,
            flags
        ) else {
            return
        }

        self.streamRef = stream
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
    }

    private func handleRawEventPaths(_ rawPaths: [String]) {
        let prefix = watchedRootPath.hasSuffix("/") ? watchedRootPath : (watchedRootPath + "/")
        var matchedAny = false

        for raw in rawPaths {
            let stdPath = URL(fileURLWithPath: raw).standardizedFileURL.path
            var rel: String
            if stdPath.hasPrefix(prefix) {
                rel = String(stdPath.dropFirst(prefix.count))
            } else if stdPath == watchedRootPath {
                continue
            } else {
                continue
            }
            rel = rel.precomposedStringWithCanonicalMapping
            if GitService.isSupportedDocument(rel) {
                pendingRelativePaths.insert(rel)
                matchedAny = true
            }
        }

        guard matchedAny else { return }

        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let paths = Array(self.pendingRelativePaths).sorted()
            self.pendingRelativePaths.removeAll()
            DispatchQueue.main.async {
                self.onDocumentsSettled(paths)
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }
}
