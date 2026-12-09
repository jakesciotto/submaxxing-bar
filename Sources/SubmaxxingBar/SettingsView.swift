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
    static let column: CGFloat = 64
    static let menuColumn: CGFloat = 130

    let store: UsageStore
    @Bindable var settings: AppSettings
    var fixedNow: Date?
    let keyForm = OpenRouterKeyForm()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Form {
                Section("Subscriptions") {
                    HStack(spacing: 0) {
                        Spacer()
                        Text("Popover").frame(width: Self.column)
                        Text("Menu bar").frame(width: Self.menuColumn)
                    }
                    .face(10, .medium)
                    .foregroundStyle(.secondary)
                    ForEach(ProviderID.allCases) { id in
                        ProviderRow(id: id, store: store, settings: settings, now: fixedNow ?? context.date)
                    }
                }
                OpenRouterSection(store: store, form: keyForm)
                Section("Menu bar") {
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
                Section("Popover") {
                    Toggle(isOn: $settings.showSpend) {
                        Text("Show spend rows")
                        Text("Extra usage, credits, on-demand")
                    }
                }
                Section("Refresh") {
                    Picker("Check every", selection: $settings.refreshMinutes) {
                        ForEach(AppSettings.refreshChoices, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    Toggle("Launch at login", isOn: $settings.launchAtLogin)
                    if let error = settings.launchAtLoginError {
                        Text(error).face(11).foregroundStyle(.red)
                    }
                }
                Section {
                    LabeledContent {
                        Button("Copy") { Task { await store.copyDiagnostics() } }
                    } label: {
                        Text("Diagnostics")
                        Text(store.diagnosticsMessage ?? "No tokens or account details.")
                    }
                } footer: {
                    Text("\(AppInfo.name) \(AppInfo.version)").face(10).foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .formStyle(.grouped)
            .face(13)
            .scrollDisabled(true)
            .frame(width: 540)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ProviderRow: View {
    let id: ProviderID
    let store: UsageStore
    let settings: AppSettings
    let now: Date

    var body: some View {
        let status = self.status
        HStack(spacing: 10) {
            Circle().fill(status.color).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(id.displayName).face(13, .medium)
                    if let plan = store.entries[id]?.snapshot?.plan { PlanBadge(text: plan) }
                }
                Text(status.text)
                    .face(11)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("Show \(id.displayName) in popover", isOn: popoverBinding)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .frame(width: SettingsView.column)
            Picker("Menu bar for \(id.displayName)", selection: choiceBinding) {
                Text("Off").tag(AppSettings.off)
                Text("Highest").tag(AppSettings.highest)
                ForEach(meterChoices, id: \.self) { Text($0).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(width: SettingsView.menuColumn)
            .disabled(!settings.enabled.contains(id))
        }
        .padding(.vertical, 2)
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

    private var status: (color: Color, text: String) {
        guard settings.enabled.contains(id) else { return (.gray, "Hidden") }
        guard let entry = store.entries[id] else { return (.gray, "Checking…") }
        switch (entry.snapshot, entry.error) {
        case (let snapshot?, nil):
            let minutes = Int(now.timeIntervalSince(snapshot.fetchedAt) / 60)
            return (.green, minutes < 1 ? "Updated now" : "Updated \(minutes)m ago")
        case (_, .notConfigured?):
            return (.gray, "Not found")
        case (_, .needsSignIn(let hint)?):
            return (.orange, hint)
        case (_?, let error?):
            return (.orange, "Stale. \(error.message)")
        case (nil, let error?):
            return (.red, error.message)
        case (nil, nil):
            return (.gray, "Checking…")
        }
    }
}

struct OpenRouterSection: View {
    let store: UsageStore
    @Bindable var form: OpenRouterKeyForm

    var body: some View {
        Section {
            if let saved = form.saved {
                LabeledContent {
                    Button("Remove") { form.remove(store: store) }
                        .disabled(!OpenRouterKey.isSaved)
                } label: {
                    Text("API key")
                    Text(OpenRouterKey.isSaved ? saved : "\(saved) from OPENROUTER_API_KEY")
                }
            } else {
                LabeledContent {
                    HStack(spacing: 6) {
                        SecureField("OpenRouter API key", text: $form.draft, prompt: Text("sk-or-v1-…"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 200)
                            .onSubmit { form.save(store: store) }
                        Button("Save") { form.save(store: store) }
                            .disabled(form.draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                } label: {
                    Text("API key")
                    Text("Shows the key's spend limit")
                }
            }
            if let error = form.error {
                Text(error).face(11).foregroundStyle(.red)
            }
        } header: {
            Text("OpenRouter")
        } footer: {
            Text("A management key also shows account credits. Stored readable only by you.")
                .face(10).foregroundStyle(.tertiary)
        }
    }
}

/// Holds the key field outside the view: SwiftUI's State macro has no plugin in the Command Line Tools.
@MainActor
@Observable
final class OpenRouterKeyForm {
    var draft = ""
    private(set) var saved = OpenRouterKey.load().map(OpenRouterKey.hint)
    private(set) var error: String?

    func save(store: UsageStore) {
        do {
            try OpenRouterKey.save(draft)
            draft = ""
            error = nil
            saved = OpenRouterKey.load().map(OpenRouterKey.hint)
            store.settings.enabled.insert(.openrouter)
            Task { await store.refresh(force: true, manual: true) }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func remove(store: UsageStore) {
        OpenRouterKey.remove()
        saved = OpenRouterKey.load().map(OpenRouterKey.hint)
        Task { await store.refresh(force: true, manual: true) }
    }
}
