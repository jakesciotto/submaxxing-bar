import AppKit
import LimitsCore

let arguments = CommandLine.arguments

if arguments.contains("--breakdown") {
    func show(_ id: ProviderID, _ breakdown: Breakdown, cold: TimeInterval, warm: TimeInterval?) {
        let timing = warm.map { String(format: "%.2fs cold, %.2fs warm", cold, $0) } ?? String(format: "%.2fs", cold)
        print("== \(id.displayName): \(timing)")
        if let failure = breakdown.failure { print("  \(failure)") }
        let (recent, overall) = id.breakdownColumns
        for row in breakdown.rows {
            print(String(format: "  %@ %@ %5.1f%%   %@ %5.1f%%", row.model.padding(toLength: 24, withPad: " ", startingAt: 0) as NSString, recent as NSString, row.recent * 100, overall as NSString, row.overall * 100))
        }
    }
    Task {
        for id in [ProviderID.claude, .codex, .antigravity] {
            let index = BreakdownIndex(provider: id)
            let start = Date()
            let first = await index.compute()
            let cold = Date().timeIntervalSince(start)
            _ = await index.compute()
            show(id, first, cold: cold, warm: Date().timeIntervalSince(start) - cold)
        }
        if arguments.contains("--cursor") {
            await CursorProvider().resetDeniedAccess()
            let start = Date()
            let breakdown = await CursorBreakdown.load()
            show(.cursor, breakdown, cold: Date().timeIntervalSince(start), warm: nil)
        }
        exit(0)
    }
    dispatchMain()
} else if arguments.contains("--dump") {
    Task {
        print(await Diagnostics.report(providers: Providers.all))
        exit(0)
    }
    dispatchMain()
} else if let index = arguments.firstIndex(of: "--render-menubar"), index + 1 < arguments.count {
    Preview.renderMenuBar(to: arguments[index + 1])
    exit(0)
} else if let index = arguments.firstIndex(of: "--render-fonts"), index + 1 < arguments.count {
    Preview.renderFonts(to: arguments[index + 1], dark: arguments.contains("--dark"))
    exit(0)
} else if let index = arguments.firstIndex(of: "--render-preview"), index + 1 < arguments.count {
    let typeface = arguments.firstIndex(of: "--font").flatMap { arguments.indices.contains($0 + 1) ? Typeface(rawValue: arguments[$0 + 1]) : nil } ?? .mono
    Preview.render(to: arguments[index + 1], dark: arguments.contains("--dark"), settingsPage: arguments.contains("--settings"), update: arguments.contains("--update"), typeface: typeface)
    exit(0)
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.mainMenu = SettingsWindow.editMenu()
    let store = UsageStore(providers: arguments.contains("--demo") ? Demo.providers : Providers.all, settings: AppSettings())
    let controller = StatusItemController(store: store)
    store.start()
    Updater.shared.start()
    withExtendedLifetime(controller) { app.run() }
}
