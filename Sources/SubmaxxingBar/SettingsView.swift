import AppKit
import LimitsCore
import SwiftUI

@MainActor
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?

    func show(store: UsageStore) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store, settings: store.settings)))
            window.title = AppInfo.name
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// AppKit sends Cmd+V and the other edit shortcuts through the main menu. An agent app has none
    /// by default, so the shortcuts never reach a text field. The menu stays hidden.
    static func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z").keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let item = NSMenuItem()
        item.submenu = edit
        let menu = NSMenu()
        menu.addItem(item)
        return menu
    }
}

struct SettingsView: View {
    static let column: CGFloat = 56
    static let menuColumn: CGFloat = 116

    let store: UsageStore
    @Bindable var settings: AppSettings
    var fixedNow: Date?
    var keyForm = OpenRouterKeyForm()
    var updater = Updater.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Form {
                Section {
                    ForEach(ProviderID.allCases) { id in
                        ProviderRow(id: id, store: store, settings: settings)
                        if id == .openrouter { KeyRow(store: store, form: keyForm) }
                    }
                } header: {
                    HStack(spacing: 0) {
                        Text("Subscriptions")
                        Spacer()
                        Text("Popover").face(10, .medium).foregroundStyle(.secondary).frame(width: Self.column)
                        Text("Menu bar").face(10, .medium).foregroundStyle(.secondary).frame(width: Self.menuColumn)
                    }
                }
                Section("Menu bar") {
                    LabeledContent("Preview") { MenuBarPreview(store: store, settings: settings) }
                    Picker("Style", selection: $settings.menuBarStyle) {
                        ForEach(MenuBarStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Labels", selection: $settings.menuBarLabels) {
                        ForEach(MenuBarLabels.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .disabled(settings.menuBarStyle == .compact)
                    Toggle("Show percent", isOn: $settings.showPercent)
                }
                Section("General") {
                    Toggle("Show spend rows", isOn: $settings.showSpend)
                        .help("Extra usage, credits and on-demand spend")
                    Picker("Check usage every", selection: $settings.refreshMinutes) {
                        ForEach(AppSettings.refreshChoices, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    Toggle("Launch at login", isOn: $settings.launchAtLogin)
                    if let error = settings.launchAtLoginError {
                        Text(error).face(11).foregroundStyle(.red)
                    }
                }
                Section {
                    AboutRow(updater: updater, now: fixedNow ?? context.date)
                    LabeledContent {
                        Button("Copy") { Task { await store.copyDiagnostics() } }
                            .controlSize(.small)
                    } label: {
                        Text("Diagnostics")
                        Text(store.diagnosticsMessage ?? "No tokens or account details.")
                    }
                }
            }
            .formStyle(.grouped)
            .face(12)
            .scrollDisabled(true)
            .frame(width: 470)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ProviderRow: View {
    let id: ProviderID
    let store: UsageStore
    let settings: AppSettings

    var body: some View {
        let status = self.status
        HStack(spacing: 9) {
            SubIconView(id: id, size: 15)
                .foregroundStyle(settings.enabled.contains(id) ? .primary : .tertiary)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(status.color).frame(width: 6, height: 6)
                        .background(Circle().fill(Color(nsColor: .controlBackgroundColor)).frame(width: 9, height: 9))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(id.displayName).face(12, .medium)
                    if let plan = store.entries[id]?.snapshot?.plan { PlanBadge(text: plan) }
                }
                if let text = status.text {
                    Text(text)
                        .face(10)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            Toggle("Show \(id.displayName) in popover", isOn: popoverBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .frame(width: SettingsView.column)
            Picker("Menu bar for \(id.displayName)", selection: choiceBinding) {
                Text("Off").tag(AppSettings.off)
                Text("Highest").tag(AppSettings.highest)
                ForEach(meterChoices, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(width: SettingsView.menuColumn)
            .disabled(!settings.enabled.contains(id))
        }
        .help(id.sourceDescription)
    }

    private var popoverBinding: Binding<Bool> {
        Binding(
            get: { settings.enabled.contains(id) },
            set: { isOn in
                if isOn {
                    settings.enabled.insert(id)
                    Task { await store.refresh(force: true) }
                } else {
                    settings.enabled.remove(id)
                }
            }
        )
    }

    private var choiceBinding: Binding<String> {
        Binding(
            get: { settings.menuBarChoice(for: id) },
            set: { settings.menuBarChoices[id] = $0 }
        )
    }

    private var meterChoices: [String] {
        let snapshot = store.entries[id]?.snapshot
        var labels = (snapshot?.groups ?? []) + (snapshot?.meters.filter { $0.kind == .quota }.map(\.label) ?? [])
        let current = settings.menuBarChoice(for: id)
        if current != AppSettings.off, current != AppSettings.highest, !labels.contains(current) {
            labels.append(current)
        }
        return labels
    }

    /// A healthy or hidden sub shows only its dot. A second line appears only when something needs attention.
    private var status: (color: Color, text: String?) {
        guard settings.enabled.contains(id), let entry = store.entries[id] else { return (.gray, nil) }
        switch (entry.snapshot, entry.error) {
        case (_?, nil): return (.green, nil)
        case (_, .notConfigured?): return (.gray, "Not found")
        case (_, .needsSignIn(let hint)?): return (.orange, hint)
        case (_?, let error?): return (.orange, "Stale. \(error.message)")
        case (nil, let error?): return (.red, error.message)
        case (nil, nil): return (.gray, nil)
        }
    }
}

struct KeyRow: View {
    let store: UsageStore
    @Bindable var form: OpenRouterKeyForm

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("API key").face(11).foregroundStyle(.secondary)
                if let saved = form.saved {
                    Text(saved.source == .environment ? "\(saved.hint) from OPENROUTER_API_KEY" : saved.hint).face(11)
                    Spacer()
                    Button("Remove") { form.remove(store: store) }
                        .controlSize(.small)
                        .disabled(saved.source == .environment)
                } else if form.loaded {
                    SecureField("OpenRouter API key", text: $form.draft, prompt: Text("sk-or-v1-…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .onSubmit { form.save(store: store) }
                    Button("Save") { form.save(store: store) }
                        .controlSize(.small)
                        .disabled(form.draft.trimmingCharacters(in: .whitespaces).isEmpty || form.isSaving)
                } else {
                    Spacer()
                }
            }
            if let error = form.error {
                Text(error).face(10).foregroundStyle(.red)
            }
        }
        .padding(.leading, 24)
        .help("Saved in your login Keychain. A management key also shows account credits.")
    }
}

struct MenuBarPreview: View {
    let store: UsageStore
    let settings: AppSettings

    var body: some View {
        let segments = store.menuBarSegments
        Group {
            if segments.isEmpty {
                Text("Nothing to show").face(11).foregroundStyle(.secondary)
            } else {
                Image(nsImage: MenuBarImage.make(segments, showPercent: settings.showPercent, percentSign: settings.menuBarStyle == .compact))
                    .accessibilityLabel("Menu bar preview")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
    }
}

struct AboutRow: View {
    let updater: Updater
    let now: Date

    var body: some View {
        HStack(spacing: 11) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(AppInfo.name) \(AppInfo.version)").face(12, .semibold)
                status.face(10).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            action
        }
    }

    @ViewBuilder private var status: some View {
        if !updater.canUpdate {
            Text("Updates work only in the installed app.").foregroundStyle(.secondary)
        } else {
            switch updater.state {
            case .idle:
                Text("Checks for updates every 6 hours.").foregroundStyle(.secondary)
            case .checking:
                Text("Checking for updates…").foregroundStyle(.secondary)
            case .upToDate(let date):
                Text("Up to date. Checked \(ago(date)).").foregroundStyle(.secondary)
            case .checkFailed(let reason):
                Text("Could not check for updates. \(reason)").foregroundStyle(.orange)
            case .available(let release):
                HStack(spacing: 4) {
                    Text("Version \(release.version.description) is out.").foregroundStyle(.secondary)
                    Button("What's new") { NSWorkspace.shared.open(release.page) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
            case .working(_, let step):
                Text("\(step). The app restarts when it is done.").foregroundStyle(.secondary)
            case .failed(_, let reason):
                Text(reason).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var action: some View {
        if updater.canUpdate {
            switch updater.state {
            case .available:
                Button("Update now") { Task { await updater.install() } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            case .checking, .working:
                ProgressView().controlSize(.small)
            case .failed:
                Button("Try again") { Task { await updater.install() } }.controlSize(.small)
            default:
                Button("Check now") { Task { await updater.check() } }.controlSize(.small)
            }
        }
    }

    private func ago(_ date: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "just now" }
        return minutes < 60 ? "\(minutes)m ago" : "\(minutes / 60)h ago"
    }
}

/// Holds the key field outside the view: SwiftUI's State macro has no plugin in the Command Line Tools.
@MainActor
@Observable
final class OpenRouterKeyForm {
    var draft = ""
    private(set) var saved: OpenRouterKey.Saved?
    private(set) var loaded = false
    private(set) var isSaving = false
    private(set) var error: String?

    init() {
        Task { await reload() }
    }

    init(preview saved: OpenRouterKey.Saved?) {
        self.saved = saved
        loaded = true
    }

    func reload() async {
        saved = await OpenRouterKey.saved()
        loaded = true
    }

    func save(store: UsageStore) {
        guard !isSaving else { return }
        let key = draft
        isSaving = true
        Task {
            do {
                try await OpenRouterKey.save(key)
                draft = ""
                error = nil
                await reload()
                store.settings.enabled.insert(.openrouter)
                await store.refresh(force: true, manual: true)
            } catch {
                self.error = error.localizedDescription
            }
            isSaving = false
        }
    }

    func remove(store: UsageStore) {
        Task {
            await OpenRouterKey.remove()
            await reload()
            await store.refresh(force: true, manual: true)
        }
    }
}
