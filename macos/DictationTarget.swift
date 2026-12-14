import AppKit
import ApplicationServices

struct DictationTarget {
    let processID: pid_t
    let field: AXUIElement

    static func focused() -> Self? {
        guard AXIsProcessTrusted(), let process = NSWorkspace.shared.frontmostApplication,
              process.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let application = AXUIElementCreateApplication(process.processIdentifier)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let field = value as! AXUIElement
        let role = textAttribute(kAXRoleAttribute, of: field)
        let subrole = textAttribute(kAXSubroleAttribute, of: field)
        guard role == kAXTextFieldRole || role == kAXTextAreaRole || role == kAXComboBoxRole,
              subrole != kAXSecureTextFieldSubrole else { return nil }
        return Self(processID: process.processIdentifier, field: field)
    }

    private static func textAttribute(_ key: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, key as CFString, &value)
        return value as? String
    }

    func insert(_ text: String) -> Bool {
        guard let current = Self.focused(), processID == current.processID, CFEqual(field, current.field)
        else { return false }
        let selected = kAXSelectedTextAttribute as CFString
        var writable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(current.field, selected, &writable) == .success, writable.boolValue {
            return AXUIElementSetAttributeValue(current.field, selected, text as CFString) == .success
        }
        // Some web editors expose their focused field but accept edits only as key events.
        let source = CGEventSource(stateID: .hidSystemState)
        var events: [CGEvent] = []
        var chunk: [UniChar] = []
        for character in text {
            let units = Array(String(character).utf16)
            if chunk.count + units.count > 16, !chunk.isEmpty {
                guard let pair = Self.keyEvents(chunk, source: source) else { return false }
                events.append(contentsOf: pair)
                chunk.removeAll(keepingCapacity: true)
            }
            chunk.append(contentsOf: units)
        }
        if !chunk.isEmpty {
            guard let pair = Self.keyEvents(chunk, source: source) else { return false }
            events.append(contentsOf: pair)
        }
        guard let latest = Self.focused(), processID == latest.processID, CFEqual(field, latest.field)
        else { return false }
        events.forEach { $0.postToPid(processID) }
        return true
    }

    private static func keyEvents(_ text: [UniChar], source: CGEventSource?) -> [CGEvent]? {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = []
            text.withUnsafeBufferPointer {
                event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
            }
        }
        return [down, up]
    }
}
