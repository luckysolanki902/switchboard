import Foundation

/// Every value read from config.json or typed by the user passes through here before it is used
/// in a path, a plist, a shell snippet, or a process argument.
public enum Validator {
    public static let maxProfiles = 40
    public static let reservedAliases: Set<String> = ["claude", "codex", "switchboard", "sudo", "sh", "zsh", "bash", "env", "exec", "command"]

    public static func validate(_ c: Config) throws {
        guard c.version == Config.currentVersion else { throw SwitchboardError("Unsupported config version \(c.version).") }
        guard c.profiles.count <= maxProfiles else { throw SwitchboardError("At most \(maxProfiles) profiles are supported.") }
        var ids = Set<String>(), aliases = Set<String>(), folders = Set<String>(), launchers = Set<String>(), defaults = Set<AppKind>()
        for p in c.profiles {
            try validate(p)
            guard ids.insert(p.id).inserted else { throw SwitchboardError("Duplicate profile id \(p.id).") }
            guard launchers.insert(p.launcherName.lowercased()).inserted else {
                throw SwitchboardError("Another \(p.app.displayName) profile is already called \"\(p.name)\".")
            }
            if let a = p.alias, !aliases.insert(a).inserted { throw SwitchboardError("The shortcut \(a) is used twice.") }
            // Each terminal account folder belongs to one profile, including the app's stock one.
            let cliKey = p.adoptedFolder ?? (p.isDefault ? "." + p.app.rawValue : "id:" + p.id)
            if !folders.insert(cliKey).inserted { throw SwitchboardError("~/\(cliKey) is used by two profiles.") }
            if p.isDefault, !defaults.insert(p.app).inserted {
                throw SwitchboardError("Only one \(p.app.displayName) profile can use the app's original account.")
            }
        }
        for (key, path) in c.appPaths {
            guard let app = AppKind(rawValue: key) else { throw SwitchboardError("Unknown app \"\(key)\" in appPaths.") }
            try validateAppPath(path, app: app)
        }
    }

    public static func validate(_ p: Profile) throws {
        try validateID(p.id)
        try validateName(p.name)
        guard isHexColor(p.color) else { throw SwitchboardError("Colors must look like #3366FF.") }
        guard SymbolCatalog.all.contains(p.symbol) else { throw SwitchboardError("Unknown icon \"\(p.symbol)\"; run switchboard icons.") }
        if let a = p.alias { try validateAlias(a, app: p.app) }
        if let f = p.adoptedFolder { try validateAdoptedFolder(f, app: p.app) }
    }

    public static func validateID(_ id: String) throws {
        let ok = (1...40).contains(id.count)
            && id.unicodeScalars.allSatisfy { isLowerAlnum($0) || $0 == "-" }
            && id.unicodeScalars.first.map(isLowerAlnum) == true
        guard ok else { throw SwitchboardError("Invalid profile id \"\(id)\".") }
    }

    public static func validateName(_ name: String) throws {
        guard name == name.trimmingCharacters(in: .whitespacesAndNewlines), (1...40).contains(name.count) else {
            throw SwitchboardError("Names must be 1–40 characters with no leading or trailing spaces.")
        }
        guard name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }) else {
            throw SwitchboardError("Names cannot contain control characters or line breaks.")
        }
        // Names become launcher file names in ~/Applications.
        guard !name.contains(where: { "/\\:".contains($0) }), !name.hasPrefix(".") else {
            throw SwitchboardError("Names cannot contain / \\ : or start with a dot.")
        }
    }

    /// A profile may take over its own app's command (a Claude profile can be `claude`), so you
    /// choose which account plain `claude` uses. Every other existing command is refused.
    public static func validateAlias(_ a: String, app: AppKind? = nil) throws {
        let scalars = Array(a.unicodeScalars)
        let ok = (1...32).contains(scalars.count)
            && ("a"..."z").contains(scalars[0])
            && scalars.allSatisfy { isLowerAlnum($0) || $0 == "-" || $0 == "_" }
            && scalars.last != "-"
        guard ok else {
            throw SwitchboardError("Shortcuts must start with a letter and use only a–z, 0–9, - and _ (max 32), e.g. claude-work.")
        }
        guard !reservedAliases.contains(a) || a == app?.cliCommand else { throw SwitchboardError("\"\(a)\" would hide an existing command; pick another shortcut.") }
    }

    /// Adopted folders are a bare name in your home folder: ".claude" or ".codex", optionally with
    /// a suffix such as ".claude2" or ".codex-work". Never a path.
    public static func validateAdoptedFolder(_ name: String, app: AppKind) throws {
        let prefix = "." + app.rawValue
        let suffix = name.dropFirst(prefix.count)
        let ok = name.hasPrefix(prefix) && suffix.count <= 32
            && suffix.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || "-_.".unicodeScalars.contains($0) }
            && !name.contains("..")
        guard ok else {
            throw SwitchboardError("Only a folder directly in your home folder named \(prefix)<something> can be adopted, such as ~/\(prefix)2.")
        }
    }

    public static func validateAppPath(_ path: String, app: AppKind) throws {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix("/"), url.pathExtension == "app", !url.pathComponents.contains(".."),
              path.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            throw SwitchboardError("The \(app.displayName) app path must be an absolute path to a .app bundle.")
        }
    }

    public static func isHexColor(_ s: String) -> Bool {
        s.count == 7 && s.hasPrefix("#") && s.dropFirst().allSatisfy { $0.isHexDigit && $0.isASCII }
    }

    /// Accepts "#RRGGBB" or a color name from `namedColors`, returns uppercase "#RRGGBB".
    public static func normalizeColor(_ input: String) throws -> String {
        let s = input.trimmingCharacters(in: .whitespaces).lowercased()
        if let named = namedColors[s] { return named }
        let hex = s.hasPrefix("#") ? s : "#" + s
        guard isHexColor(hex) else {
            throw SwitchboardError("Unknown color \"\(input)\". Use #RRGGBB or one of: \(namedColors.keys.sorted().joined(separator: ", ")).")
        }
        return hex.uppercased()
    }

    public static let namedColors: [String: String] = [
        "red": "#E5484D", "orange": "#F76B15", "amber": "#FFB224", "yellow": "#F5D90A", "green": "#30A46C",
        "mint": "#3DD68C", "teal": "#12A594", "cyan": "#05A2C2", "blue": "#0090FF", "indigo": "#3E63DD",
        "purple": "#8E4EC6", "pink": "#D6409F", "brown": "#AD7F58", "gray": "#8B8D98", "black": "#1C1C1F",
        "white": "#F0F0F3", "clay": "#D97757",
    ]

    private static func isLowerAlnum(_ u: Unicode.Scalar) -> Bool { ("a"..."z").contains(u) || ("0"..."9").contains(u) }
}

/// The icons a profile can use. A fixed list keeps rendering predictable and config values inert.
public enum SymbolCatalog {
    public static let all: [String] = [
        "person.fill", "briefcase.fill", "house.fill", "building.2.fill", "graduationcap.fill", "star.fill",
        "bolt.fill", "flame.fill", "leaf.fill", "heart.fill", "moon.fill", "sun.max.fill", "cloud.fill",
        "sparkles", "brain.head.profile", "lightbulb.fill", "hammer.fill", "wrench.and.screwdriver.fill",
        "terminal.fill", "chevron.left.forwardslash.chevron.right", "cpu.fill", "globe", "flag.fill",
        "bookmark.fill", "tag.fill", "crown.fill", "shield.fill", "lock.fill", "key.fill", "paperplane.fill",
        "gamecontroller.fill", "music.note", "camera.fill", "paintbrush.fill", "pencil", "book.fill",
        "cart.fill", "dollarsign.circle.fill", "atom", "flask.fill", "tortoise.fill", "hare.fill",
        "pawprint.fill", "ladybug.fill", "fish.fill", "circle.fill", "square.fill", "triangle.fill",
        "diamond.fill", "hexagon.fill", "1.circle.fill", "2.circle.fill", "3.circle.fill", "4.circle.fill",
        "5.circle.fill", "rectangle.stack.fill", "person.2.fill",
    ]
    public static let fallback = "circle.fill"
}
