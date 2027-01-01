import AppKit
import Carbon.HIToolbox
import SwiftUI

struct SnapShortcut: Codable, Equatable {
    var keyCode: UInt32
    var flags: UInt
    /// Written by version 1. The label is worked out from the key code instead.
    var key: String

    static let snip = SnapShortcut(kVK_ANSI_S)
    static let text = SnapShortcut(kVK_ANSI_T)
    static let record = SnapShortcut(kVK_ANSI_R)

    init(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [.option, .shift]) {
        keyCode = UInt32(code)
        flags = modifiers.intersection([.control, .option, .shift, .command]).rawValue
        key = Self.name(of: keyCode)
    }

    /// Function keys work alone. Everything else needs ⌘, ⌥ or ⌃.
    init?(_ event: NSEvent) {
        let isFunctionKey = Self.functionKeys[Int(event.keyCode)] != nil
        guard isFunctionKey || !event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return nil }
        self.init(Int(event.keyCode), event.modifierFlags)
        if key.isEmpty { return nil }
    }

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: flags) }
    func matches(_ other: SnapShortcut) -> Bool { keyCode == other.keyCode && flags == other.flags }

    var label: String {
        let symbols: [(NSEvent.ModifierFlags, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return symbols.filter { modifiers.contains($0.0) }.map(\.1).joined() + Self.name(of: keyCode)
    }

    fileprivate var carbonModifiers: UInt32 {
        let pairs: [(NSEvent.ModifierFlags, Int)] = [(.command, cmdKey), (.option, optionKey), (.shift, shiftKey), (.control, controlKey)]
        return UInt32(pairs.filter { modifiers.contains($0.0) }.reduce(0) { $0 | $1.1 })
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13",
        kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"]
    private static let namedKeys: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "Space", kVK_LeftArrow: "←", kVK_RightArrow: "→",
        kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"]

    /// The letter printed on the key, also while a Hebrew or Greek layout is active.
    private static func name(of keyCode: UInt32) -> String {
        if let name = functionKeys[Int(keyCode)] ?? namedKeys[Int(keyCode)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let layout = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { raw in
            UCKeyTranslate(raw.bindMemory(to: UCKeyboardLayout.self).baseAddress!, UInt16(keyCode),
                           UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
            .trimmingCharacters(in: .controlCharacters.union(.whitespaces))
    }
}

/// System-wide shortcuts. macOS tells us about these keys and no others.
final class SnapHotKeys {
    private static let signature: OSType = 0x4253_4E50 // BSNP
    private static let escapeID: UInt32 = 1000

    private var keys: [EventHotKeyRef] = []
    private var escapeKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    var perform: ((SnapCommand) -> Void)?
    /// Set while the screen is dimmed. Esc then works whichever app has the keyboard.
    var escape: (() -> Void)? { didSet { updateEscape() } }

    init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let context, let event else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
                  id.signature == SnapHotKeys.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<SnapHotKeys>.fromOpaque(context).takeUnretainedValue().pressed(id.id)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    deinit {
        clear()
        escape = nil
        if let handler { RemoveEventHandler(handler) }
    }

    private func pressed(_ id: UInt32) {
        if id == Self.escapeID { escape?(); return }
        let all = SnapCommand.allCases
        if Int(id) < all.count { perform?(all[Int(id)]) }
    }

    func clear() {
        keys.forEach { UnregisterEventHotKey($0) }
        keys.removeAll()
    }

    /// Returns the commands whose shortcut is held by another app.
    func set(_ shortcuts: [SnapCommand: SnapShortcut]) -> Set<SnapCommand> {
        clear()
        var failed = Set<SnapCommand>()
        for (index, command) in SnapCommand.allCases.enumerated() {
            guard let shortcut = shortcuts[command] else { continue }
            if let key = register(shortcut.keyCode, shortcut.carbonModifiers, UInt32(index)) { keys.append(key) }
            else { failed.insert(command) }
        }
        return failed
    }

    private func updateEscape() {
        if escape != nil, escapeKey == nil {
            escapeKey = register(UInt32(kVK_Escape), 0, Self.escapeID)
        } else if escape == nil, let key = escapeKey {
            UnregisterEventHotKey(key)
            escapeKey = nil
        }
    }

    private func register(_ code: UInt32, _ modifiers: UInt32, _ id: UInt32) -> EventHotKeyRef? {
        var key: EventHotKeyRef?
        let status = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &key)
        return status == noErr ? key : nil
    }
}

/// A shortcut you change by clicking it and typing a new one.
struct ShortcutRow: View {
    let command: SnapCommand
    @ObservedObject var preferences: SnapPreferences
    /// Shared by all rows, so only one listens at a time.
    @Binding var listening: SnapCommand?
    @State private var monitor: Any?

    private var isListening: Bool { listening == command }

    var body: some View {
        SettingsRow(command.title, detail: preferences.taken.contains(command) ? "Another app uses this shortcut." : nil) {
            Button {
                listening = isListening ? nil : command
            } label: {
                Text(isListening ? "Type a shortcut" : preferences.settings.shortcuts[command]?.label ?? "None")
                    .foregroundStyle(isListening || preferences.settings.shortcuts[command] == nil ? .secondary : .primary)
                    .frame(minWidth: 58)
            }
            .systemGlassButton()
            .help("Click, then type a shortcut. Delete clears it.")
            .accessibilityLabel("Shortcut for \(command.title)")
        }
        .onChange(of: isListening) { _, on in on ? listen() : stop() }
        .onDisappear { if isListening { listening = nil }; stop() }
    }

    private func listen() {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            switch Int(event.keyCode) {
            case kVK_Escape: break
            case kVK_Delete, kVK_ForwardDelete: preferences.assign(nil, to: command)
            default:
                guard let shortcut = SnapShortcut(event) else { NSSound.beep(); return nil }
                preferences.assign(shortcut, to: command)
            }
            listening = nil
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
