import AppKit
import ApplicationServices

struct SelectionContext {
    let text: String
    let editable: Bool
    let element: AXUIElement?
}

/// Lit le texte sélectionné dans l'app au premier plan.
@MainActor
enum SelectionReader {
    /// Voie propre : l'API d'accessibilité (pas de presse-papiers touché).
    static func readViaAccessibility() -> SelectionContext? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
              let text = value as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable)
        return SelectionContext(text: text, editable: settable.boolValue, element: element)
    }

    /// Voie de secours (navigateurs, apps Electron…) : ⌘C puis restauration du presse-papiers.
    static func readViaCopy(_ completion: @escaping (String?) -> Void) {
        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard)
        let before = pasteboard.changeCount
        KeySender.press(keyCode: 8, flags: .maskCommand) // C
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            var text: String?
            if pasteboard.changeCount != before {
                text = pasteboard.string(forType: .string)
                snapshot.restore(to: pasteboard)
            }
            completion(text)
        }
    }

    /// Le clic a-t-il eu lieu sur du texte ? (curseur en I ou élément texte sous la souris)
    static func pointLooksLikeText(_ point: NSPoint) -> Bool {
        if let cursor = NSCursor.currentSystem,
           cursor.hotSpot == NSCursor.iBeam.hotSpot, cursor.image.size == NSCursor.iBeam.image.size {
            return true
        }
        guard AXIsProcessTrusted() else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(primaryHeight - point.y), &element) == .success,
              let element else { return false }
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXStaticText", "AXWebArea", "AXComboBox"]
        return textRoles.contains((role as? String) ?? "")
    }

    /// Remplace la sélection (majuscules…) : accessibilité d'abord, sinon ⌘V.
    static func replaceSelection(with text: String, element: AXUIElement?) {
        if let element,
           AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString, text as CFTypeRef) == .success {
            return
        }
        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        KeySender.press(keyCode: 9, flags: .maskCommand) // V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { snapshot.restore(to: pasteboard) }
    }
}

struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    init(_ pasteboard: NSPasteboard) {
        items = (pasteboard.pasteboardItems ?? []).map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { contents[type] = data }
            }
            return contents
        }
    }

    func restore(to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { contents -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}

enum KeySender {
    static func press(keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cgAnnotatedSessionEventTap)
        up?.post(tap: .cgAnnotatedSessionEventTap)
    }
}
