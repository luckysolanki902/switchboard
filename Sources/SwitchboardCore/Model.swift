import Foundation

/// The two desktop apps (and their matching CLIs) that Switchboard manages.
public enum AppKind: String, Codable, CaseIterable, Sendable {
    case claude
    case codex

    public var displayName: String { self == .claude ? "Claude" : "Codex" }
    public var bundleID: String { self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex" }
    /// Apple Developer Team ID that signs the official app. Switchboard refuses to launch, or to
    /// hand a sign-in link to, anything not signed by this team.
    public var teamID: String { self == .claude ? "Q6L2SF6YDW" : "2DC432GLL2" }
    public var urlScheme: String { rawValue }
    public var cliCommand: String { rawValue }
    /// Points the app and its CLI at a profile's own account folder.
    public var homeVariable: String { self == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME" }
    /// Variables that make the CLI ignore the profile's login and use a key instead.
    public var credentialOverrideVariables: [String] {
        self == .claude ? ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN"] : ["OPENAI_API_KEY", "CODEX_API_KEY"]
    }
    /// Small generic glyph drawn on profile icons to tell the two apps apart. Not a vendor logo.
    public var badgeGlyph: String { self == .claude ? "✻" : ">_" }
}

public struct Profile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var app: AppKind
    public var name: String
    /// "#RRGGBB".
    public var color: String
    /// An SF Symbol name from `SymbolCatalog.all`.
    public var symbol: String
    /// Optional shell command name, such as `claude-work`, created by `switchboard shell-init`.
    public var alias: String?
    /// The account the app already uses (its standard data folders). Never deleted by Switchboard.
    public var isDefault: Bool
    /// An existing account folder in your home folder that this profile uses in place, such as
    /// ".claude2". Only the name is stored, and Switchboard never deletes it.
    public var adoptedFolder: String?

    public init(id: String, app: AppKind, name: String, color: String, symbol: String, alias: String? = nil, isDefault: Bool = false, adoptedFolder: String? = nil) {
        self.id = id
        self.app = app
        self.name = name
        self.color = color
        self.symbol = symbol
        self.alias = alias
        self.isDefault = isDefault
        self.adoptedFolder = adoptedFolder
    }

    /// Name of the Dock/Spotlight launcher, such as "Claude Work".
    public var launcherName: String { "\(app.displayName) \(name)" }
}

public struct Config: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var profiles: [Profile]
    /// Ask which profile should receive claude:// and codex:// sign-in links.
    public var routeLinks: Bool
    /// Optional override of where each app is installed, keyed by `AppKind.rawValue`.
    public var appPaths: [String: String]
    /// Outline each Claude/Codex window in its profile's color, with the profile name on top.
    public var tintWindows: Bool

    public init(version: Int = Config.currentVersion, profiles: [Profile] = [], routeLinks: Bool = true, appPaths: [String: String] = [:], tintWindows: Bool = true) {
        self.version = version
        self.profiles = profiles
        self.routeLinks = routeLinks
        self.appPaths = appPaths
        self.tintWindows = tintWindows
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        profiles = try c.decode([Profile].self, forKey: .profiles)
        routeLinks = try c.decodeIfPresent(Bool.self, forKey: .routeLinks) ?? true
        appPaths = try c.decodeIfPresent([String: String].self, forKey: .appPaths) ?? [:]
        tintWindows = try c.decodeIfPresent(Bool.self, forKey: .tintWindows) ?? true
    }

    public func profiles(for app: AppKind) -> [Profile] { profiles.filter { $0.app == app } }
    public func defaultProfile(for app: AppKind) -> Profile? { profiles.first { $0.app == app && $0.isDefault } }
}

public struct SwitchboardError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
