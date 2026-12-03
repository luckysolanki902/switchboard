import AppKit
import SwitchboardCore

/// Outlines every Claude/Codex window in its profile's color and hangs the profile name from the
/// top edge, so two windows of the same app can be told apart at a glance.
///
/// The vendor apps are never modified. Each tint is a separate click-through panel owned by
/// Switchboard, kept directly above its window in the stacking order, so anything that covers
/// the window covers the tint too. Only window ids, owners and bounds are read from the window
/// server, which needs no Screen Recording permission.
final class WindowTinter {
    private let store: ConfigStore
    private var config: Config?
    private var configStamp: Date?
    private var timer: Timer?
    private var panels: [CGWindowID: TintPanel] = [:]
    /// Running instance pid to its profile, rebuilt when an app launches or quits.
    private var owners: [pid_t: Profile]?
    private var observers: [NSObjectProtocol] = []

    init(store: ConfigStore) { self.store = store }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.owners = nil })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.tick() })
        reload()
        // Fast enough to follow a dragged window closely; each pass is one window-list query.
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0); NotificationCenter.default.removeObserver($0) }
        observers = []
        removeAll()
    }

    /// Re-reads the config (names, colors, the on/off switch) and redraws.
    func reload() {
        config = try? store.load()
        configStamp = modificationDate()
        owners = nil
        tick()
    }

    private func modificationDate() -> Date? {
        (try? store.paths.config.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    private var ticks = 0

    private func tick() {
        ticks += 1
        // Pick up edits made with the CLI or by another window about once a second.
        if ticks % 30 == 0, modificationDate() != configStamp { reload(); return }
        guard let config, config.tintWindows else { removeAll(); return }
        let apps = AppKind.allCases.filter { config.profiles(for: $0).count > 1 }
        let bundleIDs = Set(apps.map(\.bundleID))
        guard NSWorkspace.shared.runningApplications.contains(where: { bundleIDs.contains($0.bundleIdentifier ?? "") }) else {
            removeAll()
            return
        }
        if owners == nil {
            var map: [pid_t: Profile] = [:]
            for app in apps {
                for (id, running) in InstanceFinder.scan(app, config: config, paths: store.paths).byProfile {
                    if let p = config.profiles.first(where: { $0.id == id }) { map[running.processIdentifier] = p }
                }
            }
            owners = map
        }
        guard let owners, !owners.isEmpty else { removeAll(); return }

        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let windows = list.compactMap(ServerWindow.init(info:)).filter { owners[$0.pid] != nil && WindowGeometry.isMainWindow($0) }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var seen = Set<CGWindowID>()
        for w in windows {
            guard let p = owners[w.pid] else { continue }
            seen.insert(w.id)
            let panel = panels[w.id] ?? TintPanel()
            panels[w.id] = panel
            panel.show(profile: p, frame: WindowGeometry.appKitRect(w.bounds, primaryHeight: primaryHeight), above: w.id)
        }
        for (id, panel) in panels where !seen.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
        }
    }

    private func removeAll() {
        guard !panels.isEmpty else { return }
        panels.values.forEach { $0.orderOut(nil) }
        panels = [:]
    }
}

private final class TintPanel: NSPanel {
    private let tint = TintView()
    private var shown: (frame: NSRect, profile: Profile)?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        level = .normal
        // Follows its window into full screen and across Spaces; never shows in Mission Control
        // or the window cycle on its own.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle, .transient]
        contentView = tint
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(profile p: Profile, frame: NSRect, above window: CGWindowID) {
        if shown?.frame != frame { setFrame(frame, display: false) }
        if shown?.profile != p {
            tint.profile = p
            tint.needsDisplay = true
        }
        shown = (frame, p)
        // Directly above its own window: other apps' windows on top of it hide the tint too.
        order(.above, relativeTo: Int(window))
    }
}

private final class TintView: NSView {
    var profile: Profile?
    static let border: CGFloat = 3
    static let corner: CGFloat = 12

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let p = profile else { return }
        let color = IconRenderer.color(fromHex: p.color)
        let b = Self.border

        let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: b / 2, dy: b / 2), xRadius: Self.corner, yRadius: Self.corner)
        outline.lineWidth = b
        color.setStroke()
        outline.stroke()

        // Name tag hanging from the top edge, in the empty strip above the title-bar controls.
        let ink: NSColor = IconRenderer.isLight(color) ? NSColor(white: 0.1, alpha: 1) : .white
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let text = NSAttributedString(string: p.name, attributes: [.font: font, .foregroundColor: ink])
        let symbol = NSImage(systemSymbolName: p.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold).applying(.init(paletteColors: [ink])))
        let gap: CGFloat = 4, padX: CGFloat = 9, height: CGFloat = 18
        let iconWidth = symbol.map { $0.size.width + gap } ?? 0
        let width = min(bounds.width - 2 * Self.corner, ceil(iconWidth + text.size().width) + 2 * padX)
        let tag = NSRect(x: (bounds.width - width) / 2, y: 0, width: width, height: height)
        let shape = NSBezierPath()
        let r: CGFloat = 7
        shape.move(to: NSPoint(x: tag.minX, y: tag.minY))
        shape.line(to: NSPoint(x: tag.maxX, y: tag.minY))
        shape.appendArc(withCenter: NSPoint(x: tag.maxX - r, y: tag.maxY - r), radius: r, startAngle: 0, endAngle: 90)
        shape.appendArc(withCenter: NSPoint(x: tag.minX + r, y: tag.maxY - r), radius: r, startAngle: 90, endAngle: 180)
        shape.close()
        color.setFill()
        shape.fill()

        var x = tag.minX + padX
        if let symbol {
            let s = symbol.size
            symbol.draw(in: NSRect(x: x, y: tag.midY - s.height / 2, width: s.width, height: s.height))
            x += s.width + gap
        }
        let ts = text.size()
        text.draw(with: NSRect(x: x, y: tag.midY - ts.height / 2, width: tag.maxX - padX - x, height: ts.height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
