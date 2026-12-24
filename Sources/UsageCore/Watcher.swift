import CoreServices
import Foundation

/// FSEvents 監看。系統會合併事件，閒置時不耗 CPU。
public final class Watcher {
    private var stream: FSEventStreamRef?
    private let onChange: @Sendable () -> Void

    public init(paths: [String], onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
        let existing = paths.map(expand).filter { FileManager.default.fileExists(atPath: $0) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if paths.contains(where: Watcher.isRelevant) {
                Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue().onChange()
            }
        }
        stream = FSEventStreamCreate(nil, callback, &context, existing as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 5,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    /// 只讀開啟 SQLite 也會動到 -shm，不排除的話會被自己的讀取觸發。
    static func isRelevant(_ path: String) -> Bool {
        if path.hasSuffix("-shm") { return false }
        if path.contains("/workspaceStorage/") { return path.contains("/chatSessions/") }
        return [".jsonl", ".json", ".db", ".db-wal", ".zst"].contains { path.hasSuffix($0) }
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}
