import SwiftUI
import AppKit

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general, appearance, accounts, rules, about
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .accounts: return "Accounts"
        case .rules: return "Folder rules"
        case .about: return "About"
        }
    }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintpalette"
        case .accounts: return "person.2"
        case .rules: return "folder"
        case .about: return "info.circle"
        }
    }
}

/// True inside the Settings window: panes drop their back button and fixed menu size.
struct SettingsWindowKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var inSettingsWindow: Bool { get { self[SettingsWindowKey.self] } set { self[SettingsWindowKey.self] = newValue } } }

/// A real window, so confirmations and pickers never close it the way they close the menu.
@MainActor final class SettingsController: NSObject, NSWindowDelegate {
    static let shared = SettingsController()
    private var window: NSWindow?
    private let selection = SelectionBox()

    @Observable final class SelectionBox { var section: SettingsSection = .general }

    func show(_ model: AppModel, section: SettingsSection? = nil) {
        if let section { selection.section = section }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "Anchor Settings"
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.contentMinSize = NSSize(width: 640, height: 420)
            w.contentView = NSHostingView(rootView: SettingsRoot(box: selection).environment(model))
            if !w.setFrameUsingName("AnchorSettings") { w.center() }
            w.setFrameAutosaveName("AnchorSettings")
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { window?.delegate = nil; window = nil }
}

@MainActor private struct SettingsRoot: View {
    @Bindable var box: SettingsController.SelectionBox
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: Binding(get: { box.section }, set: { if let s = $0 { box.section = s } })) { s in
                Label(s.title, systemImage: s.symbol).tag(s)
            }
            .navigationSplitViewColumnWidth(190)
        } detail: {
            Group {
                switch box.section {
                case .general: SettingsPane()
                case .appearance: AppearancePane()
                case .accounts: AccountsPane()
                case .rules: RulesPane()
                case .about: AboutPane()
                }
            }
            .environment(\.inSettingsWindow, true)
            .environment(\.isPopout, true)
        }
        .tint(Clay.accent)
        .id(model.config.accent ?? "orange")   // accent colours resolve at draw time; rebuild to repaint
    }
}

// MARK: appearance

@MainActor struct AppearancePane: View {
    @Environment(AppModel.self) private var model
    @State private var custom = Color.blue

    private var current: String { model.config.accent ?? AccentChoice.orange.rawValue }

    var body: some View {
        PaneScaffold(title: "Appearance") {
            PaneSection(title: "Accent colour", footer: "System follows the accent colour in System Settings. Limit bars keep their own grey, amber and red.") {
                HStack(spacing: 10) {
                    ForEach(AccentChoice.allCases) { c in swatch(c) }
                    ColorPicker("Custom colour", selection: Binding(get: { custom }, set: { setCustom($0) }), supportsOpacity: false)
                        .labelsHidden().help("Custom colour")
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44)
            }
            PaneSection(title: "Theme") {
                PaneRow(title: "Appearance") {
                    Seg(label: "Theme", options: [("System", "system"), ("Light", "light"), ("Dark", "dark")],
                        selection: Binding(get: { model.config.theme ?? "system" },
                                           set: { model.config.theme = $0 == "system" ? nil : $0; model.save() }))
                }
                RowDivider()
                SwitchRow("Show the harbor scene in the menu", isOn: Binding(get: { model.config.showHarbor ?? false },
                                                                         set: { model.config.showHarbor = $0; model.save() }))
            }
        }
        .onAppear {
            if current.hasPrefix("#"), let n = UInt32(current.dropFirst(), radix: 16) { custom = Color(nsColor: NSColor(hex: n)) }
        }
    }

    private func swatch(_ c: AccentChoice) -> some View {
        let on = current == c.rawValue
        let fill: AnyShapeStyle = c.hex.map { AnyShapeStyle(Color(nsColor: NSColor(hex: $0.light))) }
            ?? AnyShapeStyle(AngularGradient(colors: [.blue, .purple, .pink, .orange, .yellow, .green, .blue], center: .center))
        return Button {
            model.config.accent = c == .orange ? nil : c.rawValue
            model.save()
        } label: {
            Circle().fill(fill).frame(width: 22, height: 22)
                .overlay(Circle().strokeBorder(.white, lineWidth: on ? 2 : 0))
                .overlay(Circle().strokeBorder(on ? Color.primary.opacity(0.6) : Clay.hairline, lineWidth: 1).padding(on ? -3 : 0))
        }
        .buttonStyle(.plain).help(c.title).accessibilityLabel(c.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func setCustom(_ c: Color) {
        custom = c
        guard let n = NSColor(c).usingColorSpace(.sRGB) else { return }
        let hex = String(format: "#%02X%02X%02X", Int(n.redComponent * 255), Int(n.greenComponent * 255), Int(n.blueComponent * 255))
        model.config.accent = hex
        model.save()
    }
}

// MARK: about

@MainActor struct AboutPane: View {
    @Environment(AppModel.self) private var model
    @State private var copied = false
    private var up: Updater { Updater.shared }

    var body: some View {
        PaneScaffold(title: "About") {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Anchor").font(.system(size: 17, weight: .semibold))
                    Text("Version \(Updater.version) (build \(Updater.build)) · \(Updater.arch)").foregroundStyle(.secondary).textSelection(.enabled)
                    Text("The right AI coding account in every folder").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            PaneSection(title: "Updates") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle).font(.system(size: 13, weight: .medium))
                        Text(statusDetail).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if up.updateAvailable {
                        Button("What's new") { NSWorkspace.shared.open(Self.notesURL(up.latest)) }.controlSize(.small)
                        Button("Update now") { up.install() }.controlSize(.small).buttonStyle(.borderedProminent)
                    } else if up.checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Button("Check now") { Task { await up.check() } }.controlSize(.small)
                    }
                }
                .frame(minHeight: 52)
                RowDivider()
                SwitchRow("Check for updates automatically", isOn: Binding(get: { model.config.checkUpdates ?? true },
                                                                       set: { model.config.checkUpdates = $0; model.save() }))
            }
            PaneSection(title: "Help", footer: "Diagnostics list versions, counts and settings only: no names, emails, folders or tokens.") {
                linkRow("Release notes", Self.notesURL(Updater.version))
                RowDivider()
                linkRow("User guide", URL(string: "https://github.com/\(Updater.repo)/blob/main/docs/USER-GUIDE.md")!)
                RowDivider()
                linkRow("Report an issue", URL(string: "https://github.com/\(Updater.repo)/issues/new")!)
                RowDivider()
                PaneRow(title: "Copy diagnostics") {
                    if copied { Text("Copied").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.diagnostics, forType: .string)
                        copied = true
                    }
                    .controlSize(.small)
                }
            }
            Text("MIT licensed. Not affiliated with Anthropic or OpenAI.").font(.system(size: 11)).foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    static func notesURL(_ v: String?) -> URL {
        v.flatMap { URL(string: "https://github.com/\(Updater.repo)/releases/tag/v\($0)") } ?? Updater.releasesURL
    }

    private var statusTitle: String {
        if up.updateAvailable, let l = up.latest { return "Anchor \(l) is available" }
        if up.checking { return "Checking for updates…" }
        if up.failed { return "Couldn't check for updates" }
        return up.lastChecked == nil ? "Not checked yet" : "You're up to date"
    }

    private var statusDetail: String {
        if up.updateAvailable { return Updater.viaHomebrew ? "Installed with Homebrew · updates through brew" : "Downloads the release, checks it and restarts" }
        guard let t = up.lastChecked else { return "Checks GitHub every 6 hours" }
        return "Checked " + t.formatted(.relative(presentation: .named))
    }

    private func linkRow(_ title: String, _ url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            PaneRow(title: title) { Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(.secondary) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
