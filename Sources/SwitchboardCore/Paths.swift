import Darwin
import Foundation

/// Every on-disk location Switchboard uses. Profile folders are derived from the validated
/// profile id and never read from config.json, so editing the config cannot point a profile
/// (or a deletion) at an arbitrary folder.
public struct Paths: Sendable {
    public let base: URL
    public let home: URL

    public init(base: URL? = nil, home: URL? = nil) {
        let h = home ?? Paths.accountHome()
        self.home = h
        self.base = base ?? h.appendingPathComponent("Library/Application Support/Switchboard", isDirectory: true)
    }

    /// The account's home from the user database, not $HOME, so the CLI and the menu-bar app
    /// always agree on locations.
    public static func accountHome() -> URL {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    public var config: URL { base.appendingPathComponent("config.json") }
    public var lock: URL { base.appendingPathComponent(".config.lock") }
    public var appLock: URL { base.appendingPathComponent(".app.lock") }
    public var profilesDir: URL { base.appendingPathComponent("profiles", isDirectory: true) }
    public var scratchDir: URL { base.appendingPathComponent("tmp", isDirectory: true) }
    public var launchersDir: URL { home.appendingPathComponent("Applications/Switchboard", isDirectory: true) }

    public func profileDir(_ id: String) -> URL { profilesDir.appendingPathComponent(id, isDirectory: true) }

    /// Electron --user-data-dir for the desktop app. Nil for the app's original account.
    public func desktopDataDir(_ p: Profile) -> URL? {
        p.isDefault ? nil : profileDir(p.id).appendingPathComponent("desktop", isDirectory: true)
    }

    /// CLAUDE_CONFIG_DIR or CODEX_HOME. Nil for the original account (~/.claude or ~/.codex).
    public func accountHome(_ p: Profile) -> URL? {
        if let folder = p.adoptedFolder {
            // The stock folder means "leave the variable unset", exactly like running the CLI
            // yourself; setting it explicitly would change where the CLI looks for its login.
            return folder == "." + p.app.rawValue ? nil : home.appendingPathComponent(folder, isDirectory: true)
        }
        if p.isDefault { return nil }
        return profileDir(p.id).appendingPathComponent(p.app == .claude ? "claude" : "codex", isDirectory: true)
    }

    /// Where the CLI keeps this profile's data, including the defaults.
    public func effectiveAccountHome(_ p: Profile) -> URL {
        accountHome(p) ?? home.appendingPathComponent(p.app == .claude ? ".claude" : ".codex", isDirectory: true)
    }
}
