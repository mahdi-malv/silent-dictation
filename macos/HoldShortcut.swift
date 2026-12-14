import AppKit
import Carbon

struct DictationShortcut: Codable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyName: String

    static let standard = Self(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | shiftKey), keyName: "Space")
    private static let modifierKeys: [(flag: NSEvent.ModifierFlags, code: UInt32, name: String)] = [
        (.control, UInt32(controlKey), "Control"),
        (.option, UInt32(optionKey), "Option"),
        (.shift, UInt32(shiftKey), "Shift"),
        (.command, UInt32(cmdKey), "Command")
    ]
    private static let keyNames = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_ANSI_KeypadEnter: "Enter", kVK_Tab: "Tab",
        kVK_Delete: "Delete", kVK_ForwardDelete: "Forward Delete", kVK_Escape: "Escape",
        kVK_LeftArrow: "Left Arrow", kVK_RightArrow: "Right Arrow", kVK_UpArrow: "Up Arrow",
        kVK_DownArrow: "Down Arrow", kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up",
        kVK_PageDown: "Page Down"
    ]

    var title: String {
        let names = Self.modifierKeys.filter { modifiers & $0.code != 0 }.map(\.name)
        return (names + [keyName]).joined(separator: "–")
    }

    init(keyCode: UInt32, modifiers: UInt32, keyName: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyName = keyName
    }

    init?(event: NSEvent) {
        let modifiers = Self.modifierKeys.filter { event.modifierFlags.contains($0.flag) }.reduce(UInt32(0)) {
            $0 | $1.code
        }
        guard modifiers != 0 else { return nil }
        let characters = event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? ""
        let keyName: String
        if let name = Self.keyNames[Int(event.keyCode)] {
            keyName = name
        } else if let code = characters.unicodeScalars.first?.value,
                  (UInt32(NSF1FunctionKey)...UInt32(NSF20FunctionKey)).contains(code) {
            keyName = "F\(code - UInt32(NSF1FunctionKey) + 1)"
        } else {
            guard !characters.isEmpty, characters.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .privateUse
            }) else { return nil }
            keyName = characters.uppercased()
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers, keyName: keyName)
    }

    static func record(current: Self) -> Self? {
        let alert = NSAlert()
        alert.messageText = "Change Dictation Shortcut"
        alert.informativeText = "Press a key with Control, Option, Shift, or Command."
        let value = NSTextField(labelWithString: current.title)
        value.frame.size.width = 280
        value.font = .systemFont(ofSize: 13, weight: .medium)
        alert.accessoryView = value
        let save = alert.addButton(withTitle: "Save")
        save.isEnabled = false
        alert.addButton(withTitle: "Cancel")
        var selection: Self?
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window === alert.window, let shortcut = Self(event: event) else { return event }
            selection = shortcut
            value.stringValue = shortcut.title
            save.isEnabled = true
            return nil
        }
        defer { if let monitor { NSEvent.removeMonitor(monitor) } }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn ? selection : nil
    }
}

final class HoldShortcut {
    private static let signature: OSType = 0x4C495044
    private var handler: EventHandlerRef?
    private var registered: (shortcut: DictationShortcut, reference: EventHotKeyRef)?
    private var hotKeyID: UInt32 = 0
    private let change: (Bool) -> Void

    init(change: @escaping (Bool) -> Void) {
        self.change = change
    }

    func register(_ shortcut: DictationShortcut) -> Bool {
        if let current = registered?.shortcut, current.keyCode == shortcut.keyCode,
           current.modifiers == shortcut.modifiers { return true }
        guard handler != nil || installHandler() else { return false }
        let id = hotKeyID &+ 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers,
                                         EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &reference)
        guard status == noErr, let reference else { return false }
        if let previous = registered, UnregisterEventHotKey(previous.reference) != noErr {
            UnregisterEventHotKey(reference)
            return false
        }
        registered = (shortcut, reference)
        hotKeyID = id
        return true
    }

    private func installHandler() -> Bool {
        let events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = events.withUnsafeBufferPointer {
            InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let event, let context else { return OSStatus(eventNotHandledErr) }
                var key = EventHotKeyID()
                let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &key)
                let owner = Unmanaged<HoldShortcut>.fromOpaque(context).takeUnretainedValue()
                guard result == noErr, key.signature == HoldShortcut.signature,
                      key.id == owner.hotKeyID else { return OSStatus(eventNotHandledErr) }
                owner.change(GetEventKind(event) == UInt32(kEventHotKeyPressed))
                return noErr
            }, $0.count, $0.baseAddress, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        return status == noErr
    }

    deinit {
        if let registered { UnregisterEventHotKey(registered.reference) }
        if let handler { RemoveEventHandler(handler) }
    }
}
