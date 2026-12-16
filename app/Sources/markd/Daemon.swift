import AppKit
import ApplicationServices
import MarkCore
import MarkUI

// MARK: - Event tap callback (passive, never swallows)

private func tapCallback(
    proxy: CGEventTapProxy, type: CGEventType,
    event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let daemon = Unmanaged<Daemon>.fromOpaque(refcon).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = daemon.eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }
    let userData = event.getIntegerValueField(.eventSourceUserData)
    let location = event.location
    // Ignore Mark's own synthetic events.
    if daemon.safetyGate.isSyntheticEvent(userData: userData, location: location) {
        return Unmanaged.passUnretained(event)
    }
    switch type {
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
        _ = daemon.safetyGate.handlePhysicalMouseMove(to: location)
    case .keyDown:
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let modifiersEmpty = !flags.contains(.maskCommand)
            && !flags.contains(.maskControl)
            && !flags.contains(.maskAlternate)
            && !flags.contains(.maskShift)
        if keyCode == 53 {
            _ = daemon.safetyGate.handlePhysicalKeyDown(
                keyCode: keyCode, modifiersEmpty: modifiersEmpty)
        }
    default:
        break
    }
    return Unmanaged.passUnretained(event)
}

// MARK: - Daemon

class Daemon: NSObject, NSApplicationDelegate {
    var config = ConfigStore.load()
    let safetyGate = SafetyGate()
    let stage = AgentStageController()
    let pill = ActionPill()
    let toast = Toast()

    private(set) lazy var engine: ActionEngine = ActionEngine(
        safetyGate: self.safetyGate,
        stage: self.stage,
        pill: self.pill,
        config: { [weak self] in self?.config ?? ConfigStore.load() },
        onBeaconDirty: { [weak self] in self?.writeBeacon() })

    var settings: SettingsWindow?
    var onboarding: OnboardingWindow?
    var eventTap: CFMachPort?
    var beaconTimer: Timer?
    var rpcPollTimer: Timer?

    // MARK: lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        MarkPaths.ensure()
        RPCServerIO.cleanupStale()

        safetyGate.pauseOnMouseMove = config.pauseOnMouseMove
        safetyGate.doubleEscAbort = config.doubleEscAbort
        safetyGate.onStateChange = { [weak self] state, reason in
            self?.handleControlStateChange(state: state, reason: reason)
        }

        HighlightHider.setHidden = { [weak self] hidden in
            self?.stage.setHiddenForCapture(hidden)
            self?.pill.setHiddenForCapture(hidden)
        }

        stage.orbAnchorProvider = { [weak self] in
            self?.pill.anchorQuartzPoint ?? CGPoint(x: 640, y: 700)
        }
        stage.screensChanged()
        installEventTap()

        let beacon = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.beaconTick()
        }
        RunLoop.main.add(beacon, forMode: .common)
        beaconTimer = beacon

        let poll = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.drainPendingRPC()
        }
        RunLoop.main.add(poll, forMode: .common)
        rpcPollTimer = poll

        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        writeBeacon()

        if !ConfigStore.hasOnboarded() && (!AX.isTrusted() || !ScreenCap.hasAccess()) {
            showSetup()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        beaconTimer?.invalidate()
        rpcPollTimer?.invalidate()
        safetyGate.onStateChange = nil
        HighlightHider.setHidden = nil
    }

    // MARK: beacon

    func didUpdateControlState() {}

    func writeBeacon() {
        let state = DaemonState(
            controlState: safetyGate.state,
            currentAction: safetyGate.currentAction,
            updatedAt: Date(),
            version: MARK_VERSION,
            screenCapture: ScreenCap.hasAccess(),
            axTrusted: AX.isTrusted())
        state.write()
        if Thread.isMainThread {
            didUpdateControlState()
        } else {
            DispatchQueue.main.async { [weak self] in self?.didUpdateControlState() }
        }
    }
    private func syncConfigFromDisk() {
        let disk = ConfigStore.load()
        config = disk
        safetyGate.pauseOnMouseMove = disk.pauseOnMouseMove
        safetyGate.doubleEscAbort = disk.doubleEscAbort
    }

    private func beaconTick() {
        syncConfigFromDisk()
        if eventTap == nil && AX.isTrusted() {
            installEventTap()
        }
        writeBeacon()
    }

    // MARK: event tap

    func installEventTap() {
        guard eventTap == nil else { return }
        guard AX.isTrusted() else { return }
        let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.rightMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    // MARK: safety state wiring

    private func handleControlStateChange(state: ControlState, reason: String?) {
        let apply = { [weak self] in
            guard let self else { return }
            switch state {
            case .paused:
                self.stage.clear(keepCursorBriefly: true)
                let text = reason ?? "Paused — mouse moved"
                let confirmation = text.hasPrefix("Confirm destructive action")
                if self.config.showActionPill {
                    self.pill.show(state: .paused,
                                   text: text,
                                   hint: confirmation ? "Confirm with user, then resume"
                                                      : "Resume in menu bar or mark resume",
                                   autoHideAfter: confirmation ? nil : TimeInterval(4))
                }
            case .aborted:
                self.stage.clear(keepCursorBriefly: false)
                if self.config.showActionPill {
                    self.pill.show(state: .aborted,
                                   text: reason ?? "Stopped — double-Esc",
                                   hint: "Resume in menu bar or mark resume",
                                   autoHideAfter: 4)
                }
            case .idle, .acting:
                break
            }
            self.writeBeacon()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    // MARK: RPC intake

    func drainPendingRPC() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.drainPendingRPC() }
            return
        }
        let pending = RPCServerIO.pendingRequests()
        guard !pending.isEmpty else { return }
        syncConfigFromDisk()
        for item in pending {
            // Remove the request file immediately upon dequeue.
            try? FileManager.default.removeItem(at: item.url)
            // Abort an in-flight action right away so a queued stop never
            // waits for the current action to finish.
            if item.request.command == "stop", safetyGate.state == .acting {
                safetyGate.manualStop(reason: "Stopped")
            }
            engine.handle(item.request) { response in
                RPCServerIO.writeResponse(response)
            }
        }
    }

    // MARK: control shortcuts (menu bar + IPC)

    func stopControl() {
        safetyGate.manualStop(reason: "Stopped")
        stage.clear(keepCursorBriefly: false)
        if config.showActionPill {
            pill.show(state: .aborted, text: "Stopped",
                      hint: "Resume in menu bar or mark resume", autoHideAfter: 4)
        }
        writeBeacon()
    }

    func resumeControl() {
        safetyGate.resume()
        stage.clear(keepCursorBriefly: false)
        pill.hide()
        writeBeacon()
    }

    func applyConfig() {
        safetyGate.pauseOnMouseMove = config.pauseOnMouseMove
        safetyGate.doubleEscAbort = config.doubleEscAbort
        if !config.showActionPill {
            pill.hide()
        }
        if eventTap == nil && AX.isTrusted() {
            installEventTap()
        }
        writeBeacon()
    }

    // MARK: windows

    @objc func screensChanged() {
        stage.screensChanged()
        pill.reposition()
    }

    func openSettings() {
        if settings == nil {
            let window = SettingsWindow(config: config,
                                        onToast: { [weak self] message in
                                            self?.toast.show(message)
                                        },
                                        onSave: { [weak self] updated in
                                            guard let self else { return }
                                            self.config = updated
                                            self.applyConfig()
                                        })
            window.onShowSetup = { [weak self] in self?.showSetup() }
            window.onClose = { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.settings = nil }
            }
            settings = window
        }
        settings?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSetup() {
        if onboarding == nil {
            let window = OnboardingWindow()
            window.onDone = { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.onboarding = nil }
            }
            onboarding = window
        }
        onboarding?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
