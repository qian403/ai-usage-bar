import CoreServices
import Foundation

/// FSEvents 監看，回報哪些工具的紀錄有變動。系統會合併事件，閒置時不耗 CPU。
public final class Watcher: @unchecked Sendable {
    /// 事件最多合併這麼久才送來。要馬上知道時用 `flush`。
    private static let latency: CFTimeInterval = 15
    private var stream: FSEventStreamRef?
    private let roots: [(path: String, tool: String)]
    private let onChange: @Sendable (Set<String>) -> Void

    public init(_ adapters: [any ToolAdapter], onChange: @escaping @Sendable (Set<String>) -> Void) {
        self.onChange = onChange
        // 事件裡是解開連結後的真實路徑。
        roots = adapters.flatMap { adapter in adapter.watched.map { (URL(filePath: expand($0)).resolvingSymlinksInPath().path, adapter.id) } }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            // 事件太多時系統只給資料夾，不知道是哪個檔案，當作有變動。
            let changed = zip(paths, UnsafeBufferPointer(start: flags, count: count)).filter { path, flags in
                flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 || Watcher.isRelevant(path)
            }.map(\.0)
            let watcher = Unmanaged<Watcher>.fromOpaque(info!).takeUnretainedValue(), tools = Watcher.tools(changed, in: watcher.roots)
            if !tools.isEmpty { watcher.onChange(tools) }
        }
        stream = FSEventStreamCreate(nil, callback, &context, Array(Set(roots.map(\.path))) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
            FSEventStreamStart(stream)
        }
    }

    /// 還在合併的事件立刻送出。
    public func flush() { if let stream { FSEventStreamFlushAsync(stream) } }

    /// 路徑屬於哪些工具。上層資料夾代表底下都可能變了；對不到的當作全部。
    static func tools(_ paths: [String], in roots: [(path: String, tool: String)]) -> Set<String> {
        paths.reduce(into: []) { result, path in
            let found = roots.filter { path == $0.path || path.hasPrefix($0.path + "/") || $0.path.hasPrefix(path.hasSuffix("/") ? path : path + "/") }.map(\.tool)
            result.formUnion(found.isEmpty ? roots.map(\.tool) : found)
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
