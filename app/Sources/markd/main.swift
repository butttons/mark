import AppKit
import MarkCore
import MarkUI

final class MarkAppDelegate: Daemon {
    private var statusItem: NSStatusItem?

    override func applicationDidFinishLaunching(_ notification: Notification) {
        super.applicationDidFinishLaunching(notification)
        setupMenuBar()
        // DistributedNotificationCenter cannot observe a nil name — each
        // command needs its own registration or nothing is ever delivered.
        for name in [IPC.rpc, IPC.openSettings, IPC.stop, IPC.resume] {
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(handleCommand(_:)),
                name: NSNotification.Name(name), object: nil)
        }
    }

    @objc func handleCommand(_ note: Notification) {
        switch note.name.rawValue {
        case IPC.rpc:
            DispatchQueue.main.async { [weak self] in self?.drainPendingRPC() }
        case IPC.openSettings:
            DispatchQueue.main.async { [weak self] in self?.openSettings() }
        case IPC.stop:
            DispatchQueue.main.async { [weak self] in self?.stopControl() }
        case IPC.resume:
            DispatchQueue.main.async { [weak self] in self?.resumeControl() }
        default:
            break
        }
    }

    func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = markMenuIcon()
            button.imagePosition = .imageLeading
            button.setAccessibilityLabel("Mark")
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        didUpdateControlState()
    }

    override func didUpdateControlState() {
        guard let button = statusItem?.button else { return }
        if button.image == nil { button.image = markMenuIcon() }
        switch safetyGate.state {
        case .idle:
            button.title = ""
            button.toolTip = "Mark — ready for agents"
        case .acting:
            let action = safetyGate.currentAction ?? "Acting"
            let compact = action.count > 22 ? String(action.prefix(21)) + "…" : action
            button.title = " \(compact)"
            button.toolTip = "Mark — \(action)"
        case .paused:
            let reason = safetyGate.reason ?? "Paused — mouse moved"
            button.title = reason.hasPrefix("Confirm destructive") ? " Confirm" : " Paused"
            button.toolTip = "Mark — \(reason)"
        case .aborted:
            button.title = " Stopped"
            button.toolTip = "Mark — \(safetyGate.reason ?? "Stopped")"
        }
    }

    @objc private func resumeFromMenu() { resumeControl() }
    @objc private func stopFromMenu() { stopControl() }
    @objc private func settingsFromMenu() { openSettings() }
    @objc private func setupFromMenu() { showSetup() }
    @objc private func quitFromMenu() { NSApp.terminate(nil) }

    private func menuAction(_ title: String, action: Selector,
                            symbol: String? = nil, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }

    private func statusLine() -> String {
        switch safetyGate.state {
        case .idle:
            return "Ready for agents"
        case .acting:
            if let action = safetyGate.currentAction { return "Acting: \(action)" }
            return "Acting"
        case .paused:
            return safetyGate.reason ?? "Paused — mouse moved"
        case .aborted:
            return safetyGate.reason ?? "Stopped"
        }
    }
}

extension MarkAppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false

        menu.addItem(NSMenuItem.sectionHeader(title: "Mark"))
        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        let state = safetyGate.state
        if state == .paused || state == .aborted {
            menu.addItem(menuAction("Resume Agent Control",
                                    action: #selector(resumeFromMenu),
                                    symbol: "play.circle.fill"))
        }
        if state == .acting {
            menu.addItem(menuAction("Emergency Stop",
                                    action: #selector(stopFromMenu),
                                    symbol: "hand.raised.fill"))
        }

        if !AX.isTrusted() || !ScreenCap.hasAccess() {
            menu.addItem(.separator())
            menu.addItem(menuAction("Permissions…",
                                    action: #selector(settingsFromMenu),
                                    symbol: "exclamationmark.triangle.fill"))
        }

        menu.addItem(.separator())
        menu.addItem(menuAction("Settings…", action: #selector(settingsFromMenu),
                                symbol: "gearshape", key: ","))
        menu.addItem(menuAction("Show Setup…", action: #selector(setupFromMenu),
                                symbol: "sparkles"))
        menu.addItem(.separator())

        let version = NSMenuItem(title: "Mark v\(MARK_VERSION)",
                                 action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(menuAction("Quit Mark", action: #selector(quitFromMenu), key: "q"))
    }
}

let delegate = MarkAppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.run()
