import AppKit
import ApplicationServices
import OSLog
import ServiceManagement

final class FinderCut: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private lazy var updater = Updater()
    private let clipboard = NSPasteboard.general
    private enum ShortcutMode: String, CaseIterable {
        case cmd = "Cmd"
        case ctrl = "Ctrl"
        case both = "Both"

        var title: String {
            switch self {
            case .cmd: return NSLocalizedString("mode.cmd", comment: "Command shortcut mode")
            case .ctrl: return NSLocalizedString("mode.ctrl", comment: "Control shortcut mode")
            case .both: return NSLocalizedString("mode.both", comment: "Both shortcut modes")
            }
        }
    }

    private let shortcutModePreference = "ShortcutMode"
    private var shortcutMode: ShortcutMode = .cmd
    private let finderID = "com.apple.finder"
    private var statusItem: NSStatusItem?
    private let loginItem = NSMenuItem()
    private let permissionsItem = NSMenuItem()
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
        let defaults = UserDefaults.standard
        let legacyMode: ShortcutMode = defaults.bool(forKey: "EnableControlShortcuts") ? .both : .cmd
        shortcutMode = defaults.string(forKey: shortcutModePreference).flatMap(ShortcutMode.init(rawValue:)) ?? legacyMode
        let modeMenu = NSMenu()
        for mode in ShortcutMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectShortcutMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = mode == shortcutMode ? .on : .off
            modeMenu.addItem(item)
        }
        let shortcuts = NSMenuItem(title: NSLocalizedString("menu.shortcuts", comment: ""), action: nil, keyEquivalent: "")
        shortcuts.submenu = modeMenu
        menu.addItem(shortcuts)
        loginItem.title = NSLocalizedString("login.toggle", comment: "")
        loginItem.action = #selector(toggleLaunchAtLogin(_:))
        loginItem.target = self
        menu.delegate = self
        menu.addItem(loginItem)
        permissionsItem.title = NSLocalizedString("menu.accessibility", comment: "")
        permissionsItem.action = #selector(openSettings)
        permissionsItem.target = self
        permissionsItem.isHidden = AXIsProcessTrusted()
        menu.addItem(permissionsItem)
        let updates = NSMenuItem(title: NSLocalizedString("menu.updates", comment: ""), action: #selector(Updater.check(_:)), keyEquivalent: "")
        updates.target = updater
        menu.addItem(updates)
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("menu.quit", comment: ""), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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

    func menuWillOpen(_ menu: NSMenu) {
        permissionsItem.isHidden = AXIsProcessTrusted()
        refreshLoginItem()
    }

    private func refreshLoginItem() {
        switch SMAppService.mainApp.status {
        case .enabled: loginItem.state = .on
        case .requiresApproval: loginItem.state = .mixed
        default: loginItem.state = .off
        }
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let service = SMAppService.mainApp
        if service.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        defer { refreshLoginItem() }
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            if service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
                return
            }
            let alert = NSAlert()
            alert.messageText = NSLocalizedString("login.failure", comment: "")
            alert.addButton(withTitle: NSLocalizedString("login.settings", comment: ""))
            alert.addButton(withTitle: NSLocalizedString("update.cancel", comment: ""))
            NSApplication.shared.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
    }

    private func updateIcon() {
        let ready = cutChangeCount != nil
        let label = ready ? NSLocalizedString("icon.ready", comment: "") : "FinderCmdX"
        let button = statusItem?.button
        button?.image = NSImage(systemSymbolName: ready ? "scissors.circle.fill" : "scissors",
                                accessibilityDescription: label)
        button?.contentTintColor = ready ? .systemOrange : nil
        button?.toolTip = label
    }

    @objc private func selectShortcutMode(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String,
              let mode = ShortcutMode(rawValue: value), mode != shortcutMode else { return }
        shortcutMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: shortcutModePreference)
        clearCut()
        if tap != nil { status.title = NSLocalizedString("status.active", comment: "") }
        item.menu?.items.forEach { $0.state = $0 === item ? .on : .off }
    }

    @objc private func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    private func connect() {
        guard AXIsProcessTrusted() else {
            status.title = NSLocalizedString("status.permission", comment: "")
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
            status.title = NSLocalizedString("status.unavailable", comment: "")
            return
        }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        status.title = NSLocalizedString("status.active", comment: "")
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
        guard type == .keyDown else { return original }
        let pressedModifiers = event.flags.intersection(modifiers)
        let usesControl = pressedModifiers == .maskControl
        let usesCommand = pressedModifiers == .maskCommand
        guard usesCommand || usesControl else { return original }

        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let cutKey: Int64 = 7
        let copyKey: Int64 = 8
        let pasteKey: Int64 = 9
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if usesCommand && (key == copyKey || (key == cutKey && !isRepeat)) {
            clearCut()
        }
        guard usesControl ? shortcutMode != .cmd : shortcutMode != .ctrl,
              key == cutKey || key == pasteKey,
              let finder = NSWorkspace.shared.frontmostApplication,
              finder.bundleIdentifier == finderID else { return original }

        let shortcutPrefix = usesControl ? ShortcutMode.ctrl.title + "+" : "⌘"
        if textHasFocus {
            if key == cutKey { status.title = String(format: NSLocalizedString("status.text", comment: ""), shortcutPrefix) }
            return original
        }

        if key == cutKey {
            guard !isRepeat else { return nil }
            clearCut()
            status.title = String(format: NSLocalizedString("status.waiting", comment: ""), shortcutPrefix)
            logger.notice("\(shortcutPrefix)X ricevuto nel Finder")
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
            status.title = String(format: NSLocalizedString("status.move", comment: ""), shortcutPrefix)
            return Unmanaged.passRetained(move)
        }
        if usesControl, let paste = shortcut(CGKeyCode(pasteKey), flags: .maskCommand) {
            return Unmanaged.passRetained(paste)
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
                status.title = NSLocalizedString("status.noCopy", comment: "")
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
                    self.status.title = NSLocalizedString("status.ready", comment: "")
                    self.logger.notice("File pronti per lo spostamento")
                } else {
                    self.status.title = NSLocalizedString("status.noFiles", comment: "")
                }
            } else if attempts > 1 {
                self.captureCopy(after: previousCount, token: token, attempts: attempts - 1)
            } else {
                self.pendingCopy = nil
                self.status.title = NSLocalizedString("status.noClipboard", comment: "")
                self.logger.notice("Appunti invariati dopo ⌘X")
            }
        }
    }

    private func refreshFocus() {
        if let cutChangeCount, clipboard.changeCount != cutChangeCount {
            clearCut()
            status.title = NSLocalizedString("status.active", comment: "")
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
