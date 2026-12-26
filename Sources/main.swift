import AppKit
import ServiceManagement

@MainActor
final class App: NSObject, NSApplicationDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let info = NSMenuItem()
    private let folder = NSMenuItem()
    private let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let key = "destinationBookmark"
    private var running = false
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: "SnoreLab Importer")
        item.button?.toolTip = "SnoreLab Importer"
        let menu = NSMenu()
        menu.addItem(info)
        menu.addItem(folder)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Choose Destination…", action: #selector(choose), keyEquivalent: "")
        menu.addItem(withTitle: "Import Now", action: #selector(scan), keyEquivalent: "i")
        menu.addItem(withTitle: "Forget Destination", action: #selector(forget), keyEquivalent: "")
        menu.addItem(login)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit SnoreLab Importer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for entry in menu.items where entry.action != #selector(NSApplication.terminate(_:)) { entry.target = self }
        item.menu = menu
        updateLogin()
        timer = Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(scan), userInfo: nil, repeats: true)
        scan()
        if UserDefaults.standard.data(forKey: key) == nil { choose() }
    }

    private func remember(_ url: URL) throws {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        UserDefaults.standard.set(data, forKey: key)
    }

    @objc private func choose() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose a dedicated folder for SnoreLab exports. The app will check Downloads every minute."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try remember(url); scan() }
        catch { info.title = "Could not save folder access" }
    }

    @objc private func forget() {
        guard !running else { return }
        UserDefaults.standard.removeObject(forKey: key)
        scan()
    }

    @objc private func scan() {
        guard !running else { return }
        guard let data = UserDefaults.standard.data(forKey: key) else {
            info.title = "Paused · Choose a destination"
            folder.title = "No folder selected"
            folder.toolTip = nil
            return
        }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
            guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileWriteNoPermission) }
            folder.title = "To: " + url.lastPathComponent
            folder.toolTip = url.path
            running = true
            info.title = "Checking Downloads…"
            Task {
                defer { url.stopAccessingSecurityScopedResource(); running = false }
                do {
                    if stale { try remember(url) }
                    let source = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    let r = try await Task.detached { try Importer(source: source, destination: url).run() }.value
                    let time = Date().formatted(date: .omitted, time: .shortened)
                    info.title = "\(time) · \(r.copied) copied, \(r.unchanged) unchanged, \(r.errors) errors"
                } catch { info.title = "Check Downloads and destination access" }
            }
        } catch { info.title = "Access expired · Choose destination again" }
    }

    private func updateLogin() {
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        login.title = SMAppService.mainApp.status == .requiresApproval ? "Approve in Login Items…" : "Launch at Login"
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try service.register()
            }
        } catch { NSAlert(error: error).runModal() }
        updateLogin()
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
