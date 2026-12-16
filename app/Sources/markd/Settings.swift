import AppKit
import MarkCore
import MarkUI
import Observation
import ServiceManagement
import SwiftUI

// Settings = macOS System Settings-style NavigationSplitView with a collapsible
// left sidebar and focused grouped detail panes on the right.

@Observable
final class SettingsModel {
    var config: MarkConfig
    var onShowSetup: (() -> Void)?
    var onToast: ((String) -> Void)?
    private let onSave: (MarkConfig) -> Void

    init(config: MarkConfig, onSave: @escaping (MarkConfig) -> Void,
         onToast: ((String) -> Void)? = nil) {
        self.config = config
        self.onSave = onSave
        self.onToast = onToast
    }

    func update(_ mutate: (inout MarkConfig) -> Void) {
        mutate(&config)
        ConfigStore.save(config)
        onSave(config)
    }
}

final class SettingsWindow: NSWindow {
    var onShowSetup: (() -> Void)? { didSet { model.onShowSetup = onShowSetup } }
    var onClose: (() -> Void)?
    private let model: SettingsModel

    init(config: MarkConfig, onToast: ((String) -> Void)? = nil,
         onSave: @escaping (MarkConfig) -> Void) {
        let model = SettingsModel(config: config, onSave: onSave, onToast: onToast)
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                   backing: .buffered, defer: false)
        title = "Mark Settings"
        minSize = NSSize(width: 640, height: 420)
        toolbarStyle = .unified
        // ARC owns the window; isReleasedWhenClosed = true would double
        // release AppKit window internals on close.
        isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: SettingsRootView(model: model))
        hosting.sizingOptions = []
        contentView = hosting
        center()
    }

    override func close() {
        super.close()
        let callback = onClose
        onClose = nil
        // Drop the daemon's reference on a later runloop tick — never inside
        // the close call stack.
        DispatchQueue.main.async { callback?() }
    }
}

// MARK: - Sidebar sections

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case appearance
    case permissions
    case decision
    case agents

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Cursor & Control"
        case .permissions: "Permissions"
        case .decision: "Decision Model"
        case .agents: "Agents & MCP"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "cursorarrow.rays"
        case .permissions: "hand.raised.fill"
        case .decision: "brain.head.profile"
        case .agents: "puzzlepiece.extension.fill"
        }
    }

    var badgeColor: Color {
        switch self {
        case .general: Color(nsColor: .systemGray)
        case .appearance: Color(red: 0.45, green: 0.72, blue: 0.12)
        case .permissions: Color(nsColor: .systemBlue)
        case .decision: Color(nsColor: .systemPurple)
        case .agents: Color(nsColor: .systemOrange)
        }
    }
}

struct SettingsRootView: View {
    @Bindable var model: SettingsModel
    @AppStorage("MarkSettingsSectionV4") private var storedSection = SettingsSection.general.rawValue
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var activityTick = 0

    private var selection: Binding<SettingsSection?> {
        Binding(
            get: { SettingsSection(rawValue: storedSection) ?? .general },
            set: { newValue in
                if let newValue { storedSection = newValue.rawValue }
            }
        )
    }

    private var activeSection: SettingsSection {
        SettingsSection(rawValue: storedSection) ?? .general
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(SettingsSection.allCases, selection: selection) { section in
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(section.badgeColor.gradient)
                            .frame(width: 22, height: 22)
                        Image(systemName: section.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    Text(section.title)
                        .font(.system(size: 13))
                }
                .padding(.vertical, 2)
                .tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 240)
        } detail: {
            detailView(for: activeSection)
                .navigationTitle(activeSection.title)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            activityTick += 1
        }
    }

    @ViewBuilder
    private func detailView(for section: SettingsSection) -> some View {
        switch section {
        case .general:
            GeneralDetailPane(model: model, activityTick: $activityTick)
        case .appearance:
            AppearanceControlPane(model: model)
        case .permissions:
            PermissionsPane(activityTick: activityTick)
        case .decision:
            DecisionModelPane(model: model)
        case .agents:
            AgentsPane(model: model)
        }
    }
}

// MARK: - General

private struct GeneralDetailPane: View {
    let model: SettingsModel
    @Binding var activityTick: Int

    var body: some View {
        Form {
            Section("Startup") {
                Toggle("Open Mark at Login", isOn: loginBinding)
            }
            Section("Command-line tool") {
                LabeledContent {
                    HStack(spacing: 10) {
                        Label(cliInstalled ? "Installed" : "Not installed",
                              systemImage: cliInstalled ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(cliInstalled ? .green : .secondary)
                            .font(.callout)
                        Button(cliInstalled ? "Reinstall…" : "Install…") { installCLI() }
                    }
                } label: {
                    Text("`mark` on PATH")
                }
                Text("Symlinks the bundled CLI to ~/.local/bin/mark so agents and scripts can run it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Onboarding & Version") {
                LabeledContent("Setup Guide") {
                    Button("Show Setup…") { model.onShowSetup?() }
                }
                LabeledContent("Version") {
                    Text("v\(MARK_VERSION)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .formStyle(.grouped)
        .id(activityTick)
    }

    private var cliInstalled: Bool { MarkCLIInstall.isInstalled() }

    private func installCLI() {
        let message = MarkCLIInstall.perform()
        model.onToast?(message)
        activityTick += 1
    }

    private var loginBinding: Binding<Bool> {
        Binding(get: { model.config.launchAtLogin },
                set: { on in
                    do {
                        if on {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                        model.update { $0.launchAtLogin = on }
                    } catch {
                        NSSound.beep()
                    }
                })
    }
}

// MARK: - Cursor & Control

private struct AppearanceControlPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Show persistent agent cursor",
                       isOn: boolBinding(\.showCursor))
                Toggle("Show floating orb & status capsule",
                       isOn: boolBinding(\.showActionPill))
            } header: {
                Text("Visual Presence")
            } footer: {
                Text("Mark stays visible as a floating bottom-center orb and smooth arrow cursor across multi-step sessions, tucking away automatically when idle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Pause immediately on mouse movement",
                       isOn: boolBinding(\.pauseOnMouseMove))
                Toggle("Stop immediately on double-Esc",
                       isOn: boolBinding(\.doubleEscAbort))
            } header: {
                Text("Human Override")
            } footer: {
                Text("Nudging your mouse pauses the agent instantly; pressing Esc twice aborts control.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func boolBinding(_ keyPath: WritableKeyPath<MarkConfig, Bool>) -> Binding<Bool> {
        Binding(get: { model.config[keyPath: keyPath] },
                set: { value in
                    model.update { $0[keyPath: keyPath] = value }
                })
    }
}

// MARK: - Permissions

private struct PermissionsPane: View {
    let activityTick: Int

    var body: some View {
        Form {
            Section {
                permissionRow("Accessibility",
                              symbol: "accessibility",
                              allowed: AX.isTrusted(),
                              hint: "Required to inspect UI elements, click/type, and detect human overrides.") {
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                }
                permissionRow("Screen Recording",
                              symbol: "display",
                              allowed: ScreenCap.hasAccess(),
                              hint: "Required when agents request screenshots alongside the Accessibility tree.") {
                    URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                }
            } header: {
                Text("macOS Privacy Permissions")
            } footer: {
                Text("Permissions refresh automatically whenever you return to Mark.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .id(activityTick)
    }

    private func permissionRow(_ title: String, symbol: String, allowed: Bool,
                               hint: String,
                               settings: @escaping () -> URL?) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 8) {
                Label(allowed ? "Allowed" : "Not Allowed",
                      systemImage: allowed ? "checkmark.circle.fill" : "circle.dashed")
                    .font(.callout)
                    .foregroundStyle(allowed ? .green : .orange)
                if !allowed {
                    Button("Enable…") {
                        if let url = settings() { NSWorkspace.shared.open(url) }
                    }
                }
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Decision Model

private struct DecisionModelPane: View {
    let model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle("Enable System-1 decision model",
                       isOn: decisionBoolBinding(\.enabled))
                Toggle("Guard destructive actions",
                       isOn: decisionBoolBinding(\.guardDestructive))
                    .disabled(!model.config.decision.enabled)
            } header: {
                Text("System-1 Routing & Safety")
            } footer: {
                Text("Powers fast intent targeting (mark_pick / click by intent), post-action verification (mark_verify), and destructive-action confirmation pauses.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                TextField("Base URL",
                          text: decisionStringBinding(\.baseURL),
                          prompt: Text("http://localhost:8000 or https://api.typesafe.ai"))
                TextField("Model",
                          text: decisionStringBinding(\.model),
                          prompt: Text("jev-latest"))
            } header: {
                Text("Endpoint")
            } footer: {
                Text("Supports TypeSafe Jev, local Kev, and Cloudflare Clef (/v1/systemone). Configure API tokens via CLI: mark decision --help")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func decisionBoolBinding(_ keyPath: WritableKeyPath<DecisionConfig, Bool>) -> Binding<Bool> {
        Binding(get: { model.config.decision[keyPath: keyPath] },
                set: { value in
                    model.update { $0.decision[keyPath: keyPath] = value }
                })
    }

    private func decisionStringBinding(_ keyPath: WritableKeyPath<DecisionConfig, String>) -> Binding<String> {
        Binding(get: { model.config.decision[keyPath: keyPath] },
                set: { value in
                    model.update { $0.decision[keyPath: keyPath] = value }
                })
    }
}

// MARK: - Agents & MCP

private struct AgentsPane: View {
    let model: SettingsModel
    @State private var note = "Changes apply immediately."

    var body: some View {
        Form {
            Section {
                copyRow(title: "Claude Code, AGY, Cursor, VS Code…",
                        caption: "Adds the Mark MCP server. Run in a terminal (needs Node.js 18+), then restart the app.") {
                    MCPSetup.localAddCommand
                }
                copyRow(title: "Any other MCP app",
                        caption: "Paste this into the app's MCP config, then restart it.") {
                    MCPSetup.jsonSnippet(command: MCPSetup.cliPath)
                }
            } header: {
                Text("Connect agents (MCP)")
            }

            Section {
                copyRow(title: "Pi extension",
                        caption: "Run in a terminal, then restart any running pi sessions.") {
                    PiExtension.installCommand()
                }
            } header: {
                Text("Pi")
            }

            Section {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func copyRow(title: String, caption: String,
                         payload: @escaping () -> String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Button("Copy") {
                    let text = payload()
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    note = "\(title) command copied."
                    model.onToast?(note)
                }
            } label: {
                Text(title)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
