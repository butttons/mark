import AppKit
import MarkCore

/// A draggable stand-in for the Mark app bundle. Dropping it on a TCC
/// list in System Settings (Screen Recording etc.) registers the app —
/// no Finder trip. Background daemons often never appear in those lists
/// on their own.
final class PermissionDragChip: NSView, NSDraggingSource {
    private let appURL: URL

    init(appURL: URL) {
        self.appURL = appURL
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        wantsLayer = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.15).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor

        let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: appURL.path))
        icon.frame = NSRect(x: 10, y: 6, width: 32, height: 32)
        addSubview(icon)

        let label = NSTextField(labelWithString: "Drag Mark into the list")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.frame = NSRect(x: 50, y: 14, width: 150, height: 16)
        addSubview(label)

        let grip = NSTextField(labelWithString: "⠿")
        grip.font = .systemFont(ofSize: 14)
        grip.textColor = .tertiaryLabelColor
        grip.frame = NSRect(x: 210, y: 13, width: 20, height: 18)
        addSubview(grip)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 240, height: 44) }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor draggingContext: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    override func mouseDown(with event: NSEvent) {
        let item = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        item.draggingFrame = bounds
        item.imageComponentsProvider = {
            let component = NSDraggingImageComponent(key: .icon)
            component.contents = NSWorkspace.shared.icon(forFile: self.appURL.path)
            return [component]
        }
        beginDraggingSession(with: [item], event: event, source: self)
    }
}

/// Four short, skippable pages with stable navigation and native controls.
public final class OnboardingWindow: NSWindow {
    public var onDone: (() -> Void)?
    private var step = 0
    private var timer: Timer?
    private let titleLabel = MarkStyle.label("", size: 22, weight: .bold)
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = MarkStyle.label("", size: 11, color: .secondaryLabelColor)
    private let status = MarkStyle.label("", size: 12, color: .secondaryLabelColor)
    private let icon = NSImageView()
    private let action = MarkStyle.button("Continue", target: nil, action: nil)
    private let back = MarkStyle.button("Back", target: nil, action: nil)
    private let skip = MarkStyle.button("Set Up Later", target: nil, action: nil)
    private let permission = MarkStyle.button("Open System Settings…", target: nil, action: nil)
    private let cli = MarkStyle.button("Install mark into ~/.local/bin…", target: nil, action: nil)
    private let copyMCP = MarkStyle.button("Copy MCP Setup", target: nil, action: nil)
    private let copyPi = MarkStyle.button("Copy Pi Setup", target: nil, action: nil)
    private let grantedIcon = NSImageView()
    private var dragChip: PermissionDragChip?
    private var contentStack: NSStackView?

    public init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 500),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "Welcome to Mark"
        isReleasedWhenClosed = false
        build()
        showStep(0)
        center()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshPermission() }
    }
    private func build() {
        let root = NSView()
        contentView = root
        let content = NSStackView()
        contentStack = content
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 16
        content.detachesHiddenViews = true
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 52, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.heightAnchor.constraint(equalToConstant: 80).isActive = true
        icon.widthAnchor.constraint(equalToConstant: 80).isActive = true
        content.addArrangedSubview(icon)
        titleLabel.alignment = .center
        content.addArrangedSubview(titleLabel)
        bodyLabel.font = .systemFont(ofSize: 13)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.alignment = .center
        bodyLabel.preferredMaxLayoutWidth = 400
        bodyLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content.addArrangedSubview(bodyLabel)
        permission.target = self
        permission.action = #selector(openPrivacy)
        content.addArrangedSubview(permission)
        cli.target = self
        cli.action = #selector(installCLI)
        content.addArrangedSubview(cli)
        copyMCP.target = self
        copyMCP.action = #selector(copyMCPSetup)
        content.addArrangedSubview(copyMCP)
        copyPi.target = self
        copyPi.action = #selector(copyPiSetup)
        content.addArrangedSubview(copyPi)
        status.alignment = .center
        content.addArrangedSubview(status)
        grantedIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        grantedIcon.contentTintColor = .systemGreen
        grantedIcon.isHidden = true
        content.addArrangedSubview(grantedIcon)
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(footer)
        skip.target = self; skip.action = #selector(skipSetup)
        footer.addArrangedSubview(skip)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        back.target = self; back.action = #selector(goBack)
        footer.addArrangedSubview(back)
        action.target = self; action.action = #selector(primaryAction)
        action.keyEquivalent = "\r"
        footer.addArrangedSubview(action)
        let line = MarkStyle.separator()
        line.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(line)
        progress.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            progress.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 40),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -40),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 48),
            content.bottomAnchor.constraint(lessThanOrEqualTo: line.topAnchor, constant: -20),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            line.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -16),
        ])
    }
    private func showStep(_ value: Int) {
        step = value
        progress.stringValue = "Step \(step + 1) of 4"
        back.isHidden = step == 0

        let isPermissionStep = step == 1 || step == 2
        permission.isHidden = !isPermissionStep
        let isSetupStep = step == 3
        cli.isHidden = !isSetupStep
        copyMCP.isHidden = !isSetupStep
        copyPi.isHidden = !isSetupStep
        cli.title = MarkCLIInstall.isInstalled()
            ? "Reinstall mark into ~/.local/bin…"
            : "Install mark into ~/.local/bin…"
        copyMCP.toolTip = MCPSetup.localAddCommand
        copyPi.toolTip = PiExtension.installCommand()

        grantedIcon.isHidden = true
        status.stringValue = ""
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)

        if isPermissionStep {
            if dragChip == nil {
                dragChip = PermissionDragChip(appURL: Bundle.main.bundleURL)
            }
            if let chip = dragChip, chip.superview == nil {
                contentStack?.addArrangedSubview(chip)
            }
            dragChip?.isHidden = step == 1 // Accessibility lists Mark automatically
        } else {
            dragChip?.isHidden = true
        }

        action.title = step == 3 ? "Start Using Mark" : "Continue"

        switch step {
        case 0:
            icon.image = NSImage(systemSymbolName: "cursorarrow.motionlines", accessibilityDescription: nil)
            titleLabel.stringValue = "Watch Your Agents Work"
            bodyLabel.stringValue = "Mark lets Claude, AGY, and Pi see and drive your Mac with a visible cursor, target highlights, and instant override."
        case 1:
            icon.image = NSImage(systemSymbolName: "accessibility", accessibilityDescription: nil)
            titleLabel.stringValue = "Allow Accessibility"
            bodyLabel.stringValue = "Required so Mark can read UI elements, click controls, and listen for human overrides (mouse move or double-Esc)."
        case 2:
            icon.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)
            titleLabel.stringValue = "Allow Screen Recording"
            bodyLabel.stringValue = "Required when an agent requests a screenshot of a window or screen. Background apps don't always appear in the list — drag the Mark chip below into it, then toggle it on."
        default:
            icon.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            titleLabel.stringValue = "Install CLI & Connect Agents"
            bodyLabel.stringValue = "Install mark into ~/.local/bin, then copy the MCP or Pi setup so your agents can drive your Mac."
            if MarkCLIInstall.isInstalled() {
                status.stringValue = "✓ mark is linked in ~/.local/bin"
                status.textColor = .systemGreen
            }
        }
        refreshPermission()
    }
    private func refreshPermission() {
        guard step == 1 || step == 2 else { return }
        let granted = step == 1 ? AX.isTrusted() : ScreenCap.hasAccess()
        status.stringValue = granted ? "Permission granted" : "Not enabled yet — you can continue and enable it later."
        status.textColor = granted ? .systemGreen : .secondaryLabelColor
        status.font = granted ? .systemFont(ofSize: 12, weight: .semibold) : .systemFont(ofSize: 12)
        grantedIcon.image = granted ? NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: "granted") : nil
        grantedIcon.isHidden = !granted
        if granted { dragChip?.isHidden = true } else { dragChip?.isHidden = step == 1 }
        permission.isEnabled = !granted
    }
    @objc private func installCLI() {
        let message = MarkCLIInstall.perform()
        status.stringValue = "✓ \(message)"
        status.textColor = .systemGreen
        status.font = .systemFont(ofSize: 12, weight: .semibold)
        cli.title = MarkCLIInstall.isInstalled()
            ? "Reinstall mark into ~/.local/bin…"
            : "Install mark into ~/.local/bin…"
    }

    @objc private func copyMCPSetup() {
        copyToPasteboard(MCPSetup.localAddCommand, note: "Copied MCP setup to clipboard")
    }

    @objc private func copyPiSetup() {
        copyToPasteboard(PiExtension.installCommand(), note: "Copied Pi setup to clipboard")
    }

    private func copyToPasteboard(_ text: String, note: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status.stringValue = "✓ \(note)"
        status.textColor = .systemGreen
        status.font = .systemFont(ofSize: 12, weight: .semibold)
    }

    @objc private func primaryAction() {
        if step < 3 { showStep(step + 1) } else { finish() }
    }
    @objc private func goBack() { showStep(max(0, step - 1)) }
    @objc private func skipSetup() { finish() }
    @objc private func openPrivacy() {
        let pane = step == 1 ? "Privacy_Accessibility" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
    private func finish() { ConfigStore.setOnboarded(); close() }
    override public func close() {
        timer?.invalidate(); timer = nil
        onDone?()
        super.close()
    }
    public func needsShow() -> Bool { !ConfigStore.hasOnboarded() && (!AX.isTrusted() || !ScreenCap.hasAccess()) }
}
