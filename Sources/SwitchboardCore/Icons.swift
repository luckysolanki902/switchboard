import AppKit
import Foundation

/// Draws profile icons: a rounded tile in the profile color, an SF Symbol, and a small generic
/// badge that tells Claude and Codex profiles apart. No vendor artwork is used.
public enum IconRenderer {
    public static func color(fromHex hex: String) -> NSColor {
        guard Validator.isHexColor(hex), let v = UInt32(hex.dropFirst(), radix: 16) else { return .systemGray }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    public static func hex(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? .systemGray
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded()), b = Int((c.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }

    public static func isLight(_ c: NSColor) -> Bool {
        let s = c.usingColorSpace(.sRGB) ?? c
        return 0.2126 * s.redComponent + 0.7152 * s.greenComponent + 0.0722 * s.blueComponent > 0.62
    }

    public static func draw(color hex: String, symbol: String, badge: AppKind?, in rect: NSRect) {
        let base = color(fromHex: hex)
        let ink: NSColor = isLight(base) ? NSColor(white: 0.1, alpha: 1) : .white
        let s = rect.width
        let body = rect.insetBy(dx: s * 0.0977, dy: s * 0.0977)
        let tile = NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
        shadow.shadowBlurRadius = s * 0.025
        shadow.shadowOffset = NSSize(width: 0, height: -s * 0.012)
        shadow.set()
        base.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(starting: base.blended(withFraction: 0.22, of: .white) ?? base, ending: base.blended(withFraction: 0.12, of: .black) ?? base)?
            .draw(in: tile, angle: -90)

        let name = SymbolCatalog.all.contains(symbol) ? symbol : SymbolCatalog.fallback
        let config = NSImage.SymbolConfiguration(pointSize: body.width * 0.42, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [ink]))
        if let glyph = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let g = glyph.size
            let scale = min(body.width * 0.52 / g.width, body.height * 0.52 / g.height)
            let size = NSSize(width: g.width * scale, height: g.height * scale)
            let shift = badge == nil ? 0 : body.width * 0.04
            glyph.draw(in: NSRect(x: body.midX - size.width / 2 - shift, y: body.midY - size.height / 2 + shift, width: size.width, height: size.height))
        }

        guard let badge else { return }
        let d = body.width * 0.36
        let circle = NSRect(x: body.maxX - d * 0.92, y: body.minY - d * 0.08, width: d, height: d)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: circle).fill()
        base.blended(withFraction: 0.25, of: .black)?.setStroke()
        let ring = NSBezierPath(ovalIn: circle.insetBy(dx: d * 0.04, dy: d * 0.04))
        ring.lineWidth = d * 0.06
        ring.stroke()
        let text = NSAttributedString(string: badge.badgeGlyph, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: d * (badge == .claude ? 0.62 : 0.4), weight: .heavy),
            .foregroundColor: isLight(base) ? NSColor(white: 0.15, alpha: 1) : base.blended(withFraction: 0.1, of: .black) ?? base,
        ])
        let t = text.size()
        text.draw(at: NSPoint(x: circle.midX - t.width / 2, y: circle.midY - t.height / 2))
    }

    public static func image(color: String, symbol: String, badge: AppKind?, size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            draw(color: color, symbol: symbol, badge: badge, in: rect)
            return true
        }
    }

    public static func png(color: String, symbol: String, badge: AppKind?, pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        draw(color: color, symbol: symbol, badge: badge, in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.current?.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }

    /// Builds an .icns with Apple's iconutil from a private scratch folder.
    public static func writeICNS(color: String, symbol: String, badge: AppKind?, to destination: URL, scratch: URL) throws {
        try SecureFS.ensurePrivateDir(scratch)
        let set = scratch.appendingPathComponent("\(SecureFS.randomHex(6)).iconset", isDirectory: true)
        try SecureFS.ensurePrivateDir(set)
        defer { try? FileManager.default.removeItem(at: set) }
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                guard let data = png(color: color, symbol: symbol, badge: badge, pixels: size * scale) else { throw SwitchboardError("Could not draw the icon.") }
                let name = scale == 1 ? "icon_\(size)x\(size).png" : "icon_\(size)x\(size)@2x.png"
                try data.write(to: set.appendingPathComponent(name))
            }
        }
        try Exec.run("/usr/bin/iconutil", ["-c", "icns", set.path, "-o", destination.path])
    }
}

/// Per-profile launcher apps in ~/Applications/Switchboard, so each account has its own icon in
/// the Dock, Spotlight and Raycast. Each launcher is a copy of the Switchboard binary that reads
/// its profile id from its own Info.plist, opens that profile, and quits.
public enum LauncherBuilder {
    public static let profileKey = "SwitchboardProfileID"
    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

    public static func url(for p: Profile, paths: Paths) -> URL {
        paths.launchersDir.appendingPathComponent("\(p.launcherName).app", isDirectory: true)
    }

    /// The profile id of a launcher Switchboard made, or nil for anything else.
    public static func ownerID(of bundle: URL) -> String? {
        var st = stat()
        guard lstat(bundle.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = plist[profileKey] as? String,
              (plist["CFBundleIdentifier"] as? String)?.hasPrefix("local.switchboard.launcher.") == true else { return nil }
        return id
    }

    public static func existing(paths: Paths) -> [(url: URL, id: String)] {
        let items = (try? FileManager.default.contentsOfDirectory(at: paths.launchersDir, includingPropertiesForKeys: nil)) ?? []
        // Hidden entries are staging folders from a build in progress.
        return items.filter { $0.pathExtension == "app" && !$0.lastPathComponent.hasPrefix(".") }
            .compactMap { u in ownerID(of: u).map { (u, $0) } }
    }

    public static func build(for p: Profile, paths: Paths, executable: URL) throws -> URL {
        try Validator.validate(p)
        let target = url(for: p, paths: paths)
        try FileManager.default.createDirectory(at: paths.launchersDir, withIntermediateDirectories: true)
        if let owner = ownerID(of: target), owner != p.id {
            throw SwitchboardError("\(target.lastPathComponent) belongs to another profile.")
        } else if ownerID(of: target) == nil, (try? target.checkResourceIsReachable()) == true {
            throw SwitchboardError("\(target.path) already exists and was not made by Switchboard; rename the profile.")
        }

        let stage = paths.launchersDir.appendingPathComponent(".stage-\(SecureFS.randomHex(6)).app", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        let contents = stage.appendingPathComponent("Contents", isDirectory: true)
        let macos = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: executable, to: macos.appendingPathComponent("switchboard"))
        try IconRenderer.writeICNS(color: p.color, symbol: p.symbol, badge: p.app, to: resources.appendingPathComponent("AppIcon.icns"), scratch: paths.scratchDir)
        let info: [String: Any] = [
            "CFBundleIdentifier": "local.switchboard.launcher.\(p.id)",
            "CFBundleExecutable": "switchboard",
            "CFBundleName": p.launcherName,
            "CFBundleDisplayName": p.launcherName,
            "CFBundlePackageType": "APPL",
            "CFBundleIconFile": "AppIcon",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
            "LSMinimumSystemVersion": "13.0",
            "LSUIElement": true,
            profileKey: p.id,
        ]
        // Serialized, never string-built, so a profile name can't inject plist keys.
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try Exec.run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--timestamp=none", stage.path])

        // Retire this profile's older launchers (for example after a rename), then move in the new one.
        for old in existing(paths: paths) where old.id == p.id {
            _ = try? Exec.run(lsregister, ["-u", old.url.path], allowFailure: true)
            try FileManager.default.removeItem(at: old.url)
        }
        try FileManager.default.moveItem(at: stage, to: target)
        _ = try? Exec.run(lsregister, ["-f", target.path], allowFailure: true)
        return target
    }

    /// Codex needs an explicit launcher for its original account too: opening the shared
    /// ChatGPT app icon can activate a different running profile. Claude keeps its existing
    /// original-app shortcut behavior.
    @discardableResult
    public static func sync(for p: Profile, paths: Paths, executable: URL) throws -> URL? {
        if p.isDefault && p.app == .claude {
            remove(profileID: p.id, paths: paths)
            return nil
        }
        return try build(for: p, paths: paths, executable: executable)
    }

    public static func remove(profileID: String, paths: Paths) {
        for old in existing(paths: paths) where old.id == profileID {
            _ = try? Exec.run(lsregister, ["-u", old.url.path], allowFailure: true)
            try? FileManager.default.removeItem(at: old.url)
        }
    }

    /// Removes launchers whose profile no longer exists.
    public static func sweep(config: Config, paths: Paths) {
        let ids = Set(config.profiles.map(\.id))
        for old in existing(paths: paths) where !ids.contains(old.id) { remove(profileID: old.id, paths: paths) }
    }
}
