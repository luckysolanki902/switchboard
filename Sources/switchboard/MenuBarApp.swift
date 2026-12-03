import AppKit
import ServiceManagement
import SwitchboardCore

enum LauncherMode {
    static func run(profileID: String) -> Int32 {
        let store = ConfigStore()
        do {
            let c = try store.load()
            guard let p = c.profiles.first(where: { $0.id == profileID }) else {
                throw SwitchboardError("This launcher's profile was removed. Delete the launcher or re-add the profile.")
            }
            try DesktopLauncher.openAndWait(p, config: c, paths: store.paths)
            return 0
        } catch {
            NSApplication.shared.setActivationPolicy(.accessory)
            let alert = NSAlert()
            alert.messageText = "Couldn't open this profile"
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return 1
        }
    }
}

enum MenuBarApp {
    static var delegate: AppDelegate?

    static func main() -> Never {
        let app = NSApplication.shared
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        app.setActivationPolicy(.accessory)
        app.run()
        exit(0)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = ConfigStore()
    var statusItem: NSStatusItem!
    var router: LinkRouter!
    var tinter: WindowTinter!
    var settings: SettingsWindowController?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // `open Switchboard.app` from a Codex or Claude terminal hands this app that session's
        // environment. Drop it once here, before anything can be launched from the menu.
        ProfileEnvironment.detachFromCallerSession()
        // Links can arrive before launch finishes, so the router exists first.
        router = LinkRouter(store: store)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard (try? SecureFS.ensurePrivateDir(store.paths.base)) != nil, SecureFS.holdLockForever(store.paths.appLock) else {
            NSApp.terminate(nil) // Another copy is already running.
            return
        }
        if (try? store.load())?.profiles.isEmpty ?? false {
            _ = try? store.update { ProfileOps.bootstrap(&$0) }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        router.start()
        tinter = WindowTinter(store: store)
        tinter.start()
        // Several windows of one app share its Dock icon and menu-bar name, so the status item
        // shows which account the front window belongs to.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.updateIndicator() }
        }
        updateIndicator()
    }

    /// Shows the front Claude/Codex window's profile icon and name, or the plain Switchboard icon.
    func updateIndicator() {
        guard let button = statusItem?.button else { return }
        let front = NSWorkspace.shared.frontmostApplication
        if let front, let app = AppKind.allCases.first(where: { $0.bundleID == front.bundleIdentifier }),
           let c = try? store.load() {
            let map = InstanceFinder.scan(app, config: c, paths: store.paths)
            if let id = map.byProfile.first(where: { $0.value.processIdentifier == front.processIdentifier })?.key,
               let p = c.profiles.first(where: { $0.id == id }) {
                button.image = IconRenderer.image(color: p.color, symbol: p.symbol, badge: nil, size: 18)
                button.title = " " + p.name
                button.toolTip = "The front window is \(p.launcherName)"
                button.setAccessibilityLabel("Switchboard: \(p.launcherName) is in front")
                return
            }
        }
        button.image = NSImage(systemSymbolName: "rectangle.stack.badge.person.crop", accessibilityDescription: "Switchboard")
        button.title = ""
        button.toolTip = "Switchboard"
        button.setAccessibilityLabel("Switchboard")
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { router.receive(url.absoluteString) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        router.stop()
        tinter?.stop()
    }

    // Built fresh each time it opens, so running state and names are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let c = try? store.load() else {
            menu.addItem(withTitle: "Config problem; run switchboard doctor", action: nil, keyEquivalent: "")
            addFooter(menu, config: nil)
            return
        }
        for app in AppKind.allCases {
            let profiles = c.profiles(for: app)
            guard !profiles.isEmpty else { continue }
            let running = InstanceFinder.scan(app, config: c, paths: store.paths)
            let header = menu.addItem(withTitle: app.displayName, action: nil, keyEquivalent: "")
            header.isEnabled = false
            for p in profiles {
                let item = menu.addItem(withTitle: p.name, action: #selector(openProfile(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p.id
                item.image = IconRenderer.image(color: p.color, symbol: p.symbol, badge: nil, size: 18)
                item.state = running.byProfile[p.id] != nil ? .on : .off
                item.toolTip = item.state == .on ? "Running" : "Not running"
            }
            menu.addItem(.separator())
        }
        addFooter(menu, config: c)
    }

    private func addFooter(_ menu: NSMenu, config: Config?) {
        let route = menu.addItem(withTitle: "Ask Which Profile Gets Sign-in Links", action: #selector(toggleRouting), keyEquivalent: "")
        route.target = self
        route.state = config?.routeLinks == true ? .on : .off
        let tint = menu.addItem(withTitle: "Color-Code Windows", action: #selector(toggleTint), keyEquivalent: "")
        tint.target = self
        tint.state = config?.tintWindows == true ? .on : .off
        tint.toolTip = "Outline each Claude and Codex window in its profile's color, with the profile name on top"
        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Profiles…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit Switchboard", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc func openProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let c = try? store.load(), let p = c.profiles.first(where: { $0.id == id }) else { return }
        DesktopLauncher.open(p, config: c, paths: store.paths) { error in
            guard let error else { return }
            DispatchQueue.main.async { AppDelegate.showError(error) }
        }
    }

    @objc func toggleRouting() {
        do {
            try store.update { $0.routeLinks.toggle() }
            router.refreshHandlers()
        } catch { AppDelegate.showError(error) }
    }

    @objc func toggleTint() {
        do {
            try store.update { $0.tintWindows.toggle() }
            tinter.reload()
        } catch { AppDelegate.showError(error) }
    }

    @objc func toggleLoginItem() {
        do {
            let s = SMAppService.mainApp
            if s.status == .enabled { try s.unregister() } else { try s.register() }
        } catch { AppDelegate.showError(error) }
    }

    @objc func showSettings() {
        if settings == nil { settings = SettingsWindowController(store: store) { [weak self] in
            self?.router.refreshHandlers()
            self?.tinter.reload()
        } }
        settings?.present()
    }

    static func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Switchboard"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
