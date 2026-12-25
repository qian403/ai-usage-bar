import AppKit
import Carbon.HIToolbox
import SwiftUI

struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var key: String

    /// Rectangle 用掉了 ⌃⌥ 加字母，所以預設多加一個 ⌘。
    static let standard = Shortcut(keyCode: UInt32(kVK_ANSI_U), modifiers: UInt32(controlKey | optionKey | cmdKey), key: "U")

    init(keyCode: UInt32, modifiers: UInt32, key: String) { (self.keyCode, self.modifiers, self.key) = (keyCode, modifiers, key) }

    /// 至少要有 ⌘、⌃、⌥ 其中兩個，免得蓋掉一般的輸入或常用指令。
    init?(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags.intersection([.command, .control, .option]).isMultiple, let key = event.charactersIgnoringModifiers?.uppercased(),
              let scalar = key.unicodeScalars.first, scalar.value > 32, scalar.value < 0xF700 else { return nil }
        var modifiers = 0
        if flags.contains(.command) { modifiers |= cmdKey }
        if flags.contains(.control) { modifiers |= controlKey }
        if flags.contains(.option) { modifiers |= optionKey }
        if flags.contains(.shift) { modifiers |= shiftKey }
        self.init(keyCode: UInt32(event.keyCode), modifiers: UInt32(modifiers), key: key)
    }

    var text: String {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { Int(modifiers) & $0.0 != 0 }.map(\.1).joined() + key
    }
}
private extension NSEvent.ModifierFlags {
    var isMultiple: Bool { [NSEvent.ModifierFlags.command, .control, .option].filter(contains).count >= 2 }
}

/// 系統層級的快捷鍵。Carbon 的這組 API 不需要輔助使用權限。
@MainActor
final class HotKey {
    private var reference: EventHotKeyRef?
    private static var action: () -> Void = {}
    private static var isInstalled = false

    /// 回傳是否註冊成功；組合已被其他 app 佔用時會失敗。
    @discardableResult
    func register(_ shortcut: Shortcut?, action: @escaping () -> Void) -> Bool {
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        guard let shortcut else { return true }
        Self.action = action
        if !Self.isInstalled {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                MainActor.assumeIsolated { HotKey.action() }
                return noErr
            }, 1, &type, nil, nil)
            Self.isInstalled = true
        }
        return RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: 0x4149_5542, id: 1), GetApplicationEventTarget(), 0, &reference) == noErr
    }
}

/// 快捷鍵打開的面板。不去點選單列圖示，因為圖示可能被收進溢出區。
@MainActor
final class FloatingPanel {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
        override func cancelOperation(_ sender: Any?) { close() }
    }
    private var panel: Panel?
    private var observer: NSObjectProtocol?

    func toggle(_ content: some View) {
        if panel != nil { return close() }
        let host = NSHostingView(rootView: content.fixedSize().background(.regularMaterial, in: .rect(cornerRadius: 14))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] in self?.resize(to: $0) })
        // 內容高度會隨資料改變，讓視窗跟著內容走，並固定右上角。
        host.sizingOptions = .intrinsicContentSize
        let size = host.fittingSize
        let area = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let panel = Panel(contentRect: NSRect(x: area.maxX - size.width - 12, y: area.maxY - size.height - 6, width: size.width, height: size.height),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = host
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func resize(to size: CGSize) {
        guard let panel, size.height > 0, panel.frame.size != size else { return }
        panel.setFrame(NSRect(x: panel.frame.maxX - size.width, y: panel.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        panel?.close()
        panel = nil
    }
}

/// 點一下再按新的組合。
struct ShortcutField: View {
    @Binding var shortcut: Shortcut
    @State private var monitor: Any?

    var body: some View {
        Button(monitor == nil ? shortcut.text : "…") { monitor == nil ? start() : stop() }
            .monospaced()
            .onDisappear(perform: stop)
    }
    private func start() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stop() }
            else if let new = Shortcut(event) { shortcut = new; stop() }
            return nil
        }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
