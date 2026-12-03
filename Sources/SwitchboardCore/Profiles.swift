import CryptoKit
import Foundation

public enum ProfileOps {
    public static func newID() -> String { SecureFS.randomHex(6) }

    /// Finds a profile by id, shortcut, "app:name", or a name that is unique across both apps.
    public static func resolve(_ ref: String, in c: Config) throws -> Profile {
        let r = ref.trimmingCharacters(in: .whitespaces)
        if let p = c.profiles.first(where: { $0.id == r || $0.alias == r }) { return p }
        var candidates = c.profiles
        var name = r
        if let colon = r.firstIndex(of: ":"), let app = AppKind(rawValue: r[..<colon].lowercased()) {
            candidates = c.profiles(for: app)
            name = String(r[r.index(after: colon)...])
        }
        let matches = candidates.filter {
            $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.launcherName.caseInsensitiveCompare(name) == .orderedSame
        }
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            throw SwitchboardError("\"\(ref)\" matches more than one profile; use claude:\(name) or codex:\(name).")
        }
        throw SwitchboardError("No profile called \"\(ref)\". Run: switchboard list")
    }

    /// Picks the next unused color and a sensible icon for a new profile.
    public static func suggestedAppearance(for app: AppKind, in c: Config) -> (color: String, symbol: String) {
        let palette = ["#D97757", "#0090FF", "#30A46C", "#8E4EC6", "#F76B15", "#12A594", "#D6409F", "#3E63DD"]
        let used = Set(c.profiles.map(\.color))
        let color = palette.first { !used.contains($0) } ?? palette[c.profiles.count % palette.count]
        let symbols = ["person.fill", "briefcase.fill", "house.fill", "star.fill", "bolt.fill", "leaf.fill"]
        let symbol = symbols[c.profiles(for: app).count % symbols.count]
        return (color, symbol)
    }

    /// Creates a profile's private folders. Safe to call repeatedly.
    public static func prepareFolders(for p: Profile, paths: Paths, codexKeyring: Bool = true) throws {
        guard !p.isDefault else { return }
        try SecureFS.ensurePrivateDir(paths.profilesDir)
        try SecureFS.ensurePrivateDir(paths.profileDir(p.id))
        if let d = paths.desktopDataDir(p) { try SecureFS.ensurePrivateDir(d) }
        guard let accountHome = paths.accountHome(p) else { return }
        if p.adoptedFolder != nil {
            // Must already exist as a real folder you own; it is only tightened to 0700.
            var st = stat()
            guard lstat(accountHome.path, &st) == 0 else { throw SwitchboardError("\(accountHome.path) doesn't exist.") }
            try SecureFS.ensurePrivateDir(accountHome)
            return
        }
        try SecureFS.ensurePrivateDir(accountHome)
        // Set the credential store once, whichever mode the user chose at profile creation.
        if p.app == .codex {
            let toml = accountHome.appendingPathComponent("config.toml")
            let mode = codexKeyring ? "keyring" : "file"
            let settings = "# Created by Switchboard.\ncli_auth_credentials_store = \"\(mode)\"\n"
            try SecureFS.writePrivateFile(toml, Data(settings.utf8), replacing: false)
        }
    }

    /// Permanently deletes a profile's folders. Refuses the original accounts and anything that
    /// is not exactly `<base>/profiles/<id>`.
    public static func deleteData(for p: Profile, paths: Paths) throws {
        guard !p.isDefault else { throw SwitchboardError("The original \(p.app.displayName) account's data is never deleted by Switchboard.") }
        try Validator.validateID(p.id)
        let dir = paths.profileDir(p.id)
        guard SecureFS.isDirectChild(dir, of: paths.profilesDir) else { throw SwitchboardError("Refusing to delete \(dir.path).") }
        var st = stat()
        guard lstat(dir.path, &st) == 0 else { return }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw SwitchboardError("\(dir.path) is not a folder; not deleting it.") }
        if p.app == .claude, p.adoptedFolder == nil, let home = paths.accountHome(p) {
            ClaudeKeychain.deleteCredentials(configDir: home.path)
        }
        try FileManager.default.removeItem(at: dir)
    }

    /// Default profiles for the accounts the apps already use, created on first run.
    public static func bootstrap(_ c: inout Config) {
        for app in AppKind.allCases where c.defaultProfile(for: app) == nil {
            let look = suggestedAppearance(for: app, in: c)
            c.profiles.insert(Profile(id: "\(app.rawValue)-main", app: app, name: "Main", color: look.color, symbol: "person.fill", isDefault: true), at: 0)
        }
        c.profiles.sort { ($0.app.rawValue, $0.isDefault ? 0 : 1) < ($1.app.rawValue, $1.isDefault ? 0 : 1) }
    }
}

/// Claude Code stores each config folder's login in its own Keychain item, named
/// "Claude Code-credentials-<first 8 hex of sha256(config folder)>".
public enum ClaudeKeychain {
    public static func serviceName(configDir: String) -> String {
        let digest = SHA256.hash(data: Data(configDir.precomposedStringWithCanonicalMapping.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "Claude Code-credentials-\(hex.prefix(8))"
    }

    static func deleteCredentials(configDir: String) {
        let service = serviceName(configDir: configDir)
        for _ in 0..<5 {
            guard let r = try? Exec.run("/usr/bin/security", ["delete-generic-password", "-s", service], allowFailure: true), r.status == 0 else { return }
        }
    }
}
