import AppKit
import SwiftUI
import SwitchboardCore

/// Receives claude:// and codex:// links and hands each one to exactly one running profile.
///
/// - Links are held only in memory, never logged or written to disk, and dropped after 2 minutes.
/// - Sign-in style links always ask you, even with a single window open.
/// - Delivery goes to one process id after checking its code signature; nothing falls back to
///   another account.
final class LinkRouter {
    private struct Pending { let raw: String; let received: Date }

    private let store: ConfigStore
    private var queue: [Pending] = []
    private var chooser: ChooserWindowController?
    private var timer: Timer?
    private var observer: NSObjectProtocol?
    private static let maxPending = 5
    private static let maxAge: TimeInterval = 120
    static let ownBundleID = "local.switchboard.app"

    init(store: ConfigStore) { self.store = store }

    func start() {
        refreshHandlers()
        // Claude and Codex re-register themselves for their links when they start, so take the
        // links back shortly after either launches, plus a slow periodic check.
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            guard AppKind.allCases.contains(where: { $0.bundleID == id }) else { return }
            for delay in [1.0, 4.0, 10.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.refreshHandlers() }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refreshHandlers() }
        processNext()
    }

    func stop() {
        // A second menu-bar instance can quit before it has registered any handlers.
        guard let timer else { return }
        timer.invalidate()
        self.timer = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        // Give the links back to the apps when Switchboard is not running to route them.
        for app in AppKind.allCases where URLHandlers.current(app.urlScheme) == Self.ownBundleID {
            URLHandlers.set(app.urlScheme, to: app.bundleID)
        }
    }

    /// Intercepts an app's links only while routing is on and that app has 2+ profiles.
    func refreshHandlers() {
        guard let c = try? store.load() else { return }
        for app in AppKind.allCases {
            let want = c.routeLinks && c.profiles(for: app).count > 1
            let current = URLHandlers.current(app.urlScheme)
            if want, current != Self.ownBundleID {
                URLHandlers.set(app.urlScheme, to: Self.ownBundleID)
            } else if !want, current == Self.ownBundleID {
                URLHandlers.set(app.urlScheme, to: app.bundleID)
            }
        }
    }

    func receive(_ raw: String) {
        guard URLPolicy.parse(raw) != nil else { NSSound.beep(); return }
        queue.removeAll { Date().timeIntervalSince($0.received) > Self.maxAge }
        guard queue.count < Self.maxPending, !queue.contains(where: { $0.raw == raw }) else { return }
        queue.append(Pending(raw: raw, received: Date()))
        processNext()
    }

    private func processNext() {
        guard chooser == nil, !queue.isEmpty else { return }
        let item = queue.removeFirst()
        let remaining = Self.maxAge - Date().timeIntervalSince(item.received)
        guard remaining > 0, let (app, components) = URLPolicy.parse(item.raw),
              let config = try? store.load() else { processNext(); return }

        let profiles = config.profiles(for: app)
        let instances = InstanceFinder.scan(app, config: config, paths: store.paths)

        // Ordinary links with one obvious target skip the question.
        if !URLPolicy.isSensitive(components), instances.byProfile.count == 1, instances.unmanaged.isEmpty, instances.ambiguous.isEmpty,
           let only = instances.byProfile.values.first {
            send(item.raw, to: only, app: app)
            processNext()
            return
        }
        if profiles.isEmpty {
            AppDelegate.showError(SwitchboardError("A \(app.displayName) link arrived but no \(app.displayName) profiles exist. Turn routing off or add profiles."))
            processNext()
            return
        }

        let entries = profiles.map {
            ChooserEntry(profile: $0, running: instances.byProfile[$0.id] != nil, ambiguous: instances.ambiguous.contains($0.id))
        }
        let controller = ChooserWindowController(app: app, summary: URLPolicy.summary(components), entries: entries, timeout: remaining) { [weak self] chosenID in
            guard let self else { return }
            self.chooser = nil
            if let chosenID, Date().timeIntervalSince(item.received) < Self.maxAge {
                // Re-check right before sending: the window may have closed meanwhile.
                let fresh = (try? self.store.load()).map { InstanceFinder.scan(app, config: $0, paths: self.store.paths) }
                if let target = fresh?.byProfile[chosenID] {
                    self.send(item.raw, to: target, app: app)
                } else {
                    AppDelegate.showError(SwitchboardError("That profile is no longer open. Open it and start signing in again from there."))
                }
            }
            self.processNext()
        }
        chooser = controller
        controller.present()
    }

    private func send(_ raw: String, to target: NSRunningApplication, app: AppKind) {
        do { try URLDelivery.deliver(raw, to: target, app: app) } catch { AppDelegate.showError(error) }
    }
}

struct ChooserEntry: Identifiable {
    let profile: Profile
    let running: Bool
    let ambiguous: Bool
    var id: String { profile.id }
    var selectable: Bool { running && !ambiguous }
}

final class ChooserWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var completion: ((String?) -> Void)?
    private var timeoutWork: DispatchWorkItem?

    init(app: AppKind, summary: String, entries: [ChooserEntry], timeout: TimeInterval, completion: @escaping (String?) -> Void) {
        self.completion = completion
        super.init()
        let view = ChooserView(app: app, summary: summary, entries: entries) { [weak self] in self?.finish($0) }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Switchboard"
        w.contentViewController = NSHostingController(rootView: view)
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.delegate = self
        window = w
        let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    func present() {
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { finish(nil) }

    private func finish(_ id: String?) {
        guard let done = completion else { return }
        completion = nil
        timeoutWork?.cancel()
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        done(id)
    }
}

struct ChooserView: View {
    let app: AppKind
    let summary: String
    let entries: [ChooserEntry]
    let done: (String?) -> Void
    @State private var selection: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Which \(app.displayName) profile is this for?").font(.title2.bold())
            Text("Pick the profile where you started signing in or connecting. The link goes only to the profile you pick.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(summary).font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(entries) { entry in row(entry) }
                }
            }
            .frame(maxHeight: 320)
            HStack {
                Text("Closed profiles can't receive links.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { done(nil) }.keyboardShortcut(.cancelAction)
                Button("Send") { done(selection) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
            }
        }
        .padding(24)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ entry: ChooserEntry) -> some View {
        let selected = selection == entry.id
        return Button {
            if entry.selectable { selection = entry.id }
        } label: {
            HStack(spacing: 12) {
                Image(nsImage: IconRenderer.image(color: entry.profile.color, symbol: entry.profile.symbol, badge: nil, size: 32))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.profile.name).font(.headline)
                    Text(entry.ambiguous ? "Open in more than one window; close the extra one" : entry.running ? "Running" : "Not running")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(selected ? Color.accentColor.opacity(0.12) : Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected ? Color.accentColor : Color(nsColor: .separatorColor)))
            .opacity(entry.selectable ? 1 : 0.45)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!entry.selectable)
        .accessibilityLabel("\(entry.profile.name), \(entry.running ? "running" : "not running")")
    }
}
