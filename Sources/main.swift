import AppKit
import ServiceManagement

@MainActor
final class App: NSObject, NSApplicationDelegate {
    private lazy var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let info = NSMenuItem()
    private let folder = NSMenuItem()
    private let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    private let key = "destinationBookmark"
    private var running = false
    private var queued = false
    private lazy var watcher = DownloadsWatcher(changed: { [weak self] in self?.scan() },
                                                invalidated: { [weak self] in self?.restart() })

    private var window: NSWindow?
    private let pathLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private func refresh() {
        pathLabel.stringValue = folder.toolTip ?? "No destination available"
        statusLabel.stringValue = info.title
        UserDefaults.standard.set(info.title, forKey: "lastScanStatus")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    @objc private func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 510, height: 245),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "SnoreLab Importer"
            w.isReleasedWhenClosed = false
            let title = NSTextField(labelWithString: "Downloads → CSV destination")
            title.font = .boldSystemFont(ofSize: 16)
            pathLabel.isSelectable = true
            pathLabel.textColor = .secondaryLabelColor
            let buttons = NSStackView(views: [
                NSButton(title: "Choose Destination…", target: self, action: #selector(choose)),
                NSButton(title: "Import Now", target: self, action: #selector(scan)),
                NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
            ])
            let stack = NSStackView(views: [title, pathLabel, statusLabel, buttons])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 16
            stack.translatesAutoresizingMaskIntoConstraints = false
            let content = w.contentView!
            content.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
                pathLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
                statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
            ])
            w.center()
            window = w
        }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item.button?.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: "SnoreLab Importer")
        item.button?.title = "SL"
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "SnoreLab Importer"
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Importer…", action: #selector(showWindow), keyEquivalent: "")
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
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke(_:)),
            name: NSWorkspace.didWakeNotification, object: nil)
        scan()
        if SMAppService.mainApp.status != .enabled || folder.toolTip == nil { showWindow() }
    }

    @objc private func woke(_ notification: Notification) { restart() }

    private func restart() {
        watcher.stop()
        scan()
    }

    func applicationWillTerminate(_ notification: Notification) {
        watcher.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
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
        panel.message = "Choose a dedicated folder for SnoreLab exports. The app will watch Downloads for changes."
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try remember(url); restart() }
        catch { info.title = "Could not save folder access"; refresh() }
    }

    @objc private func forget() {
        guard !running else { return }
        UserDefaults.standard.removeObject(forKey: key)
        restart()
    }

    @objc private func scan() {
        guard !running else { queued = true; return }
        defer { refresh() }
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
                defer {
                    url.stopAccessingSecurityScopedResource()
                    running = false
                    refresh()
                    if queued { queued = false; scan() }
                }
                do {
                    if stale { try remember(url) }
                    let source = try FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
                    try watcher.prepare(source.resolvingSymlinksInPath())
                    let r = try await Task.detached { try Importer(source: source, destination: url).run() }.value
                    watcher.scheduleFollowUp(r.followUp)
                    let time = Date().formatted(date: .omitted, time: .shortened)
                    info.title = "\(time) · \(r.copied) copied, \(r.unchanged) unchanged, \(r.errors) errors"
                    if r.followUp != nil { info.title += " · Waiting for writes" }
                } catch let failure as ScanError {
                    info.title = "\(failure.step) failed (\(failure.code))"
                } catch {
                    let e = error as NSError
                    info.title = "Scan setup failed (\(e.domain) \(e.code))"
                }
            }
        } catch { watcher.stop(); folder.toolTip = nil; info.title = "Access expired · Choose destination again" }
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
