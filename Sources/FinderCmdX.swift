import AppKit
import ApplicationServices
import OSLog

final class FinderCut: NSObject, NSApplicationDelegate {
    private let clipboard = NSPasteboard.general
    private let finderID = "com.apple.finder"
    private var statusItem: NSStatusItem?
    private let status = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var tap: CFMachPort?
    private var permissionCheck: Timer?
    private let logger = Logger(subsystem: "local.findertaglia.utility", category: "Shortcuts")
    private var focusCheck: Timer?
    private var textHasFocus = false
    private var cutChangeCount: Int? {
        didSet { updateIcon() }
    }
    private var pendingCopy: UUID?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        status.isEnabled = false
        menu.addItem(status)
        let permissions = NSMenuItem(title: "Apri impostazioni Accessibilità", action: #selector(openSettings), keyEquivalent: "")
        permissions.target = self
        menu.addItem(permissions)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Esci da FinderCmdX", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        statusItem = item
        updateIcon()

        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(prompt as CFDictionary)
        connect()
        focusCheck = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.refreshFocus()
        }
        permissionCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.connect()
        }
    }

    private func updateIcon() {
        let ready = cutChangeCount != nil
        let label = ready ? "FinderCmdX · file pronti per lo spostamento" : "FinderCmdX"
        let button = statusItem?.button
        button?.image = NSImage(systemSymbolName: ready ? "scissors.circle.fill" : "scissors",
                                accessibilityDescription: label)
        button?.contentTintColor = ready ? .systemOrange : nil
        button?.toolTip = label
    }

    @objc private func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    private func connect() {
        guard AXIsProcessTrusted() else {
            status.title = "In attesa del permesso di Accessibilità"
            return
        }
        guard tap == nil else { return }

        let callback: CGEventTapCallBack = { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let utility = Unmanaged<FinderCut>.fromOpaque(context).takeUnretainedValue()
            return utility.handle(type, event: event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: 1 << CGEventType.keyDown.rawValue,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            status.title = "Intercettazione dei tasti non disponibile"
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        status.title = "Attivo nel Finder"
        logger.notice("Intercettazione attiva")
    }

    private func handle(_ type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let original = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            clearCut()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return original
        }

        let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        guard type == .keyDown, event.flags.intersection(modifiers) == .maskCommand else { return original }

        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let cutKey: Int64 = 7
        let copyKey: Int64 = 8
        let pasteKey: Int64 = 9
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if key == copyKey || (key == cutKey && !isRepeat) {
            clearCut()
        }
        guard key == cutKey || key == pasteKey,
              let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == finderID else { return original }

        if textHasFocus {
            if key == cutKey { status.title = "⌘X ricevuto in un campo di testo" }
            return original
        }

        if key == cutKey {
            guard !isRepeat else { return nil }
            status.title = "⌘X ricevuto · attendo il Finder"
            logger.notice("⌘X ricevuto nel Finder")
            let token = UUID()
            pendingCopy = token
            DispatchQueue.main.async { [weak self] in
                self?.copyFiles(in: finder.processIdentifier, token: token)
            }
            return nil
        }
        if let cutChangeCount, clipboard.changeCount == cutChangeCount,
           let move = shortcut(CGKeyCode(pasteKey), flags: [.maskCommand, .maskAlternate]) {
            clearCut()
            status.title = "⌘V ricevuto · spostamento inviato al Finder"
            return Unmanaged.passRetained(move)
        }
        return original
    }

    private func copyFiles(in pid: pid_t, token: UUID) {
        guard pendingCopy == token, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        let finder = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(finder, 0.1)
        let previousCount = clipboard.changeCount
        if let menuBar = attribute(kAXMenuBarAttribute, of: finder),
           CFGetTypeID(menuBar) == AXUIElementGetTypeID(),
           let copy = copyMenuItem(in: menuBar as! AXUIElement) {
            guard attribute(kAXEnabledAttribute, of: copy) as? Bool == true,
                  AXUIElementPerformAction(copy, kAXPressAction as CFString) == .success else {
                clearCut()
                status.title = "Copia non disponibile per la selezione del Finder"
                return
            }
        } else {
            // Send a complete Copy keystroke directly to Finder without re-entering the session tap.
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: 8, keyDown: isDown)
                event?.flags = .maskCommand
                event?.postToPid(pid)
            }
        }
        captureCopy(after: previousCount, token: token, attempts: 25)
    }

    private func copyMenuItem(in menuBar: AXUIElement) -> AXUIElement? {
        let sections = attribute(kAXChildrenAttribute, of: menuBar) as? [AXUIElement] ?? []
        for section in sections {
            let menus = attribute(kAXChildrenAttribute, of: section) as? [AXUIElement] ?? []
            for menu in menus {
                let items = attribute(kAXChildrenAttribute, of: menu) as? [AXUIElement] ?? []
                if let copy = items.first(where: { item in
                    let key = attribute(kAXMenuItemCmdCharAttribute, of: item) as? String
                    let modifiers = attribute(kAXMenuItemCmdModifiersAttribute, of: item) as? Int
                    return key?.lowercased() == "c" && modifiers == 0
                }) {
                    return copy
                }
            }
        }
        return nil
    }

    private func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private func shortcut(_ key: CGKeyCode, flags: CGEventFlags) -> CGEvent? {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true) else { return nil }
        event.flags = flags
        return event
    }

    private func clearCut() {
        cutChangeCount = nil
        pendingCopy = nil
    }

    private func captureCopy(after previousCount: Int, token: UUID, attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(20)) { [weak self] in
            guard let self, self.pendingCopy == token else { return }
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.finderID else {
                self.clearCut()
                return
            }
            let currentCount = self.clipboard.changeCount
            if currentCount != previousCount {
                self.pendingCopy = nil
                let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
                if self.clipboard.canReadObject(forClasses: [NSURL.self], options: options),
                   self.clipboard.changeCount == currentCount {
                    self.cutChangeCount = currentCount
                    self.status.title = "File pronti per lo spostamento"
                    self.logger.notice("File pronti per lo spostamento")
                } else {
                    self.status.title = "Il Finder non ha copiato file"
                }
            } else if attempts > 1 {
                self.captureCopy(after: previousCount, token: token, attempts: attempts - 1)
            } else {
                self.pendingCopy = nil
                self.status.title = "Il Finder non ha aggiornato gli appunti"
                self.logger.notice("Appunti invariati dopo ⌘X")
            }
        }
    }

    private func refreshFocus() {
        if let cutChangeCount, clipboard.changeCount != cutChangeCount {
            clearCut()
            status.title = "Attivo nel Finder"
        }
        guard tap != nil, let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == finderID,
              let role = focusedRole(finder.processIdentifier) else {
            textHasFocus = false
            return
        }
        textHasFocus = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role)
    }

    private func focusedRole(_ pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let focused = value as! AXUIElement
        var role: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &role) == .success,
              let roleName = role as? String else { return nil }
        return roleName
    }
}

let app = NSApplication.shared
let utility = FinderCut()
app.delegate = utility
app.setActivationPolicy(.accessory)
app.run()
