import AppKit
import Foundation
import ServiceManagement
import SwitchboardCore

enum CLI {
    static let usage = """
    switchboard: run several Claude and Codex accounts side by side.

    Profiles
      list [--json]                          Show profiles (JSON for scripts)
      add <claude|codex> <name> [options]    Add a profile and its launcher
          --color <name|#RRGGBB>  --icon <symbol>  --alias <shortcut>  --file-auth (Codex: keep auth.json)
          --adopt ~/.claude2      use an existing account folder in place (keeps its sign-in and history)
      edit <profile> [--name N] [--color C] [--icon S] [--alias A | --no-alias] [--adopt ~/.claude2 | --no-adopt]
      remove <profile> [--delete-data] [--yes]
      icons                                  List icon symbols and color names

    Use
      open <profile>                         Open the profile's desktop app (or bring it forward)
      run <profile> [-- args…]               Run the claude/codex CLI as that profile
      env <profile>                          Print the export line for that profile
      shell-init                             Print shell shortcuts; add to ~/.zshrc:
                                               eval "$(switchboard shell-init)"
    Setup
      setup                                  Create the original-account profiles and launchers
      app                                    Start the installed menu-bar app
      launchers                              Rebuild every launcher in ~/Applications/Switchboard
      routing [on|off|status]                Ask which profile gets sign-in links
      tint [on|off|status]                   Outline each window in its profile's color
      login-item [on|off]                    Start the menu-bar app at login
      doctor [--thorough]                    Check permissions, apps, signatures and routing

    A <profile> is its id, its shortcut, its name, or claude:<name> / codex:<name>.
    """

    static func run(_ argv: [String]) -> Int32 {
        do {
            try dispatch(argv)
            return 0
        } catch let e as SwitchboardError {
            fputs("switchboard: \(e.message)\n", stderr)
        } catch {
            fputs("switchboard: \(error.localizedDescription)\n", stderr)
        }
        return 1
    }

    static let store = ConfigStore()
    static var paths: Paths { store.paths }

    static func dispatch(_ argv: [String]) throws {
        guard let command = argv.first else { print(usage); return }
        var a = Arguments(Array(argv.dropFirst()))
        switch command {
        case "help", "-h", "--help": print(usage)
        case "list", "ls":
            let json = a.flag("--json")
            try a.finish()
            try list(json: json)
        case "setup":
            try a.finish()
            try setup()
        case "add": try add(&a)
        case "edit": try edit(&a)
        case "remove", "rm": try remove(&a)
        case "icons": icons()
        case "open": try open(&a)
        case "run": try runCLI(argv: Array(argv.dropFirst()))
        case "env": try env(&a)
        case "shell-init": print(Shell.initScript(config: try store.load(), executable: Exec.currentExecutable().path), terminator: "")
        case "launchers":
            try a.finish()
            try rebuildLaunchers()
        case "routing": try routing(&a)
        case "login-item": try loginItem(&a)
        case "tint": try tint(&a)
        case "doctor": doctor(&a)
        case "app":
            try a.finish()
            try openMenuBarApp()
        case "_render-icon": try renderIcon(&a)
        default: throw SwitchboardError("Unknown command \"\(command)\". Run: switchboard help")
        }
        try a.finish()
    }

    // MARK: Profiles

    static func list(json: Bool) throws {
        let c = try store.load()
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(c.profiles), as: UTF8.self))
            return
        }
        guard !c.profiles.isEmpty else { print("No profiles yet. Run: switchboard setup"); return }
        for app in AppKind.allCases {
            let ps = c.profiles(for: app)
            guard !ps.isEmpty else { continue }
            let running = InstanceFinder.scan(app, config: c, paths: paths)
            print(app.displayName)
            for p in ps {
                let state = running.byProfile[p.id] != nil ? "running" : (running.ambiguous.contains(p.id) ? "running (2+)" : "")
                let alias = p.alias.map { "  ⌘ \($0)" } ?? ""
                let desktop = p.isDefault ? "original app" : "own app"
                let folder = paths.effectiveAccountHome(p).path.replacingOccurrences(of: paths.home.path, with: "~")
                let kind = "  (\(desktop), terminal \(folder))"
                print("  \(p.id.padding(toLength: 14, withPad: " ", startingAt: 0)) \(p.name.padding(toLength: 18, withPad: " ", startingAt: 0)) \(p.color)  \(p.symbol)\(alias)\(kind)  \(state)")
            }
        }
    }

    static func setup() throws {
        let c = try store.update { ProfileOps.bootstrap(&$0) }
        for p in c.profiles { try ProfileOps.prepareFolders(for: p, paths: paths) }
        try rebuildLaunchers()
        print("Profiles ready. Add accounts with, for example:\n  switchboard add claude Work --color blue --icon briefcase.fill --alias claude-work")
    }

    static func add(_ a: inout Arguments) throws {
        let colorArg = a.option("--color"), iconArg = a.option("--icon"), alias = a.option("--alias")
        let fileAuth = a.flag("--file-auth")
        let adopted = try a.option("--adopt").map { try adoptedFolderName($0) }
        guard let appName = a.positional(), let app = AppKind(rawValue: appName.lowercased()) else {
            throw SwitchboardError("Usage: switchboard add <claude|codex> <name>")
        }
        guard let name = a.positional() else { throw SwitchboardError("Give the profile a name, e.g. switchboard add \(appName) Work") }
        try a.finish()
        if fileAuth && (app != .codex || adopted != nil) {
            throw SwitchboardError("--file-auth requires a new Codex account folder.")
        }
        var created: Profile?
        try store.update { c in
            ProfileOps.bootstrap(&c)
            let look = ProfileOps.suggestedAppearance(for: app, in: c)
            let p = Profile(id: ProfileOps.newID(), app: app, name: name.trimmingCharacters(in: .whitespaces),
                            color: try colorArg.map(Validator.normalizeColor) ?? look.color,
                            symbol: iconArg ?? look.symbol, alias: alias, adoptedFolder: adopted)
            c.profiles.append(p)
            try Validator.validate(c)
            try ProfileOps.prepareFolders(for: p, paths: paths, codexKeyring: !fileAuth)
            created = p
        }
        guard let p = created else { return }
        let launcher: URL?
        do {
            launcher = try LauncherBuilder.sync(for: p, paths: paths, executable: Exec.currentExecutable())
        } catch {
            throw SwitchboardError("Added \(p.launcherName) [\(p.id)], but its launcher could not be built: \(error.localizedDescription) Fix the error, then run switchboard launchers.")
        }
        print("Added \(p.launcherName) [\(p.id)].")
        if let launcher { print("  Launcher: \(launcher.path)") }
        print("  Desktop:  switchboard open \(p.alias ?? p.id)   then sign in with the account you want")
        print("  Terminal: switchboard run \(p.alias ?? p.id)" + (p.alias != nil ? "   (or \(p.alias!) after shell-init)" : ""))
    }

    /// Accepts "~/.claude2", "/Users/me/.claude2" or ".claude2"; the folder must sit directly in
    /// your home folder and be a real folder, not a link.
    static func adoptedFolderName(_ input: String) throws -> String {
        let expanded = input.hasPrefix("~/") ? paths.home.path + input.dropFirst(1) : input
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : paths.home.appendingPathComponent(expanded)
        guard url.standardizedFileURL.deletingLastPathComponent().path == paths.home.standardizedFileURL.path else {
            throw SwitchboardError("--adopt takes a folder directly in your home folder, such as ~/.claude2.")
        }
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw SwitchboardError("\(url.path) is not an existing folder (links aren't accepted).")
        }
        return url.lastPathComponent
    }

    static func edit(_ a: inout Arguments) throws {
        let name = a.option("--name"), color = a.option("--color"), icon = a.option("--icon"), alias = a.option("--alias")
        let noAlias = a.flag("--no-alias"), noAdopt = a.flag("--no-adopt")
        let adopt = try a.option("--adopt").map { try adoptedFolderName($0) }
        guard let ref = a.positional() else { throw SwitchboardError("Usage: switchboard edit <profile> [--name N] [--color C] [--icon S] [--alias A|--no-alias]") }
        try a.finish()
        if (alias != nil && noAlias) || (adopt != nil && noAdopt) {
            throw SwitchboardError("Choose either --alias or --no-alias, and either --adopt or --no-adopt.")
        }
        var edited: Profile?
        try store.update { c in
            let p = try ProfileOps.resolve(ref, in: c)
            guard let i = c.profiles.firstIndex(where: { $0.id == p.id }) else { return }
            if let name { c.profiles[i].name = name.trimmingCharacters(in: .whitespaces) }
            if let color { c.profiles[i].color = try Validator.normalizeColor(color) }
            if let icon { c.profiles[i].symbol = icon }
            if let alias { c.profiles[i].alias = alias }
            if noAlias { c.profiles[i].alias = nil }
            if let adopt { c.profiles[i].adoptedFolder = adopt }
            if noAdopt { c.profiles[i].adoptedFolder = nil }
            edited = c.profiles[i]
        }
        if let p = edited {
            try LauncherBuilder.sync(for: p, paths: paths, executable: Exec.currentExecutable())
            print("Updated \(p.launcherName).")
        }
    }

    static func remove(_ a: inout Arguments) throws {
        guard let ref = a.positional() else { throw SwitchboardError("Usage: switchboard remove <profile> [--delete-data] [--yes]") }
        let deleteData = a.flag("--delete-data"), yes = a.flag("--yes")
        try a.finish()
        let c = try store.load()
        let p = try ProfileOps.resolve(ref, in: c)
        if deleteData {
            guard !p.isDefault else { throw SwitchboardError("The original account's data is never deleted. Remove without --delete-data.") }
            let running = InstanceFinder.scan(p.app, config: c, paths: paths)
            guard running.byProfile[p.id] == nil, !running.ambiguous.contains(p.id) else {
                throw SwitchboardError("Quit \(p.launcherName) first.")
            }
            if !yes {
                print("This permanently deletes the sign-in, chats and settings of \(p.launcherName) in \(paths.profileDir(p.id).path).")
                print("Type the profile name to confirm: ", terminator: "")
                guard readLine()?.trimmingCharacters(in: .whitespaces) == p.name else { throw SwitchboardError("Not confirmed; nothing was removed.") }
            }
        }
        try store.update { $0.profiles.removeAll { $0.id == p.id } }
        LauncherBuilder.remove(profileID: p.id, paths: paths)
        if deleteData { try ProfileOps.deleteData(for: p, paths: paths) }
        let kept = p.adoptedFolder.map { " ~/\($0) was left untouched." } ?? (deleteData || p.isDefault ? "" : " Its data is kept in \(paths.profileDir(p.id).path).")
        print("Removed \(p.launcherName).\(kept)")
    }

    static func icons() {
        print("Icons (--icon):")
        for chunk in stride(from: 0, to: SymbolCatalog.all.count, by: 4) {
            print("  " + SymbolCatalog.all[chunk..<min(chunk + 4, SymbolCatalog.all.count)].map { $0.padding(toLength: 36, withPad: " ", startingAt: 0) }.joined())
        }
        print("\nColors (--color): any #RRGGBB, or " + Validator.namedColors.keys.sorted().joined(separator: ", "))
    }

    // MARK: Use

    static func open(_ a: inout Arguments) throws {
        guard let ref = a.positional() else { throw SwitchboardError("Usage: switchboard open <profile>") }
        try a.finish()
        let c = try store.load()
        try DesktopLauncher.openAndWait(try ProfileOps.resolve(ref, in: c), config: c, paths: paths)
    }

    /// Replaces this process with the vendor CLI, so the terminal, signals and exit code behave
    /// exactly as if you had run claude or codex yourself.
    static func runCLI(argv: [String]) throws {
        guard let ref = argv.first else { throw SwitchboardError("Usage: switchboard run <profile> [-- args…]") }
        var rest = Array(argv.dropFirst())
        if rest.first == "--" { rest.removeFirst() }
        let c = try store.load()
        let p = try ProfileOps.resolve(ref, in: c)
        try ProfileOps.prepareFolders(for: p, paths: paths)
        let current = ProcessInfo.processInfo.environment
        guard let tool = Exec.which(p.app.cliCommand, path: current["PATH"]) else {
            throw SwitchboardError("\(p.app.cliCommand) was not found on your PATH.")
        }
        for v in ProfileEnvironment.credentialOverrides(for: p.app, in: current) {
            fputs("switchboard: warning: \(v) is set, so \(p.app.cliCommand) may use it instead of \(p.launcherName)'s sign-in.\n", stderr)
        }
        let env = ProfileEnvironment.cli(for: p, paths: paths, inheriting: current).map { "\($0.key)=\($0.value)" }
        let args = [p.app.cliCommand] + rest
        let cArgs = args.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup($0) } + [nil]
        execve(tool, cArgs, cEnv)
        throw SwitchboardError("Could not start \(tool): \(String(cString: strerror(errno)))")
    }

    static func env(_ a: inout Arguments) throws {
        guard let ref = a.positional() else { throw SwitchboardError("Usage: switchboard env <profile>") }
        let p = try ProfileOps.resolve(ref, in: try store.load())
        if let home = paths.accountHome(p) {
            print("export \(p.app.homeVariable)=\(Shell.quote(home.path))")
        } else {
            print("unset \(p.app.homeVariable)")
        }
    }

    // MARK: Setup

    static func rebuildLaunchers() throws {
        let c = try store.load()
        let exe = Exec.currentExecutable()
        for p in c.profiles {
            if let u = try LauncherBuilder.sync(for: p, paths: paths, executable: exe) { print("  \(u.lastPathComponent)") }
        }
        LauncherBuilder.sweep(config: c, paths: paths)
        print("Launchers are in \(paths.launchersDir.path). Drag them to the Dock to pin them.")
    }

    static func routing(_ a: inout Arguments) throws {
        let action = a.positional() ?? "status"
        try a.finish()
        switch action {
        case "on": try store.update { $0.routeLinks = true }; print("Routing on. The menu-bar app handles links while it runs.")
        case "off":
            try store.update { $0.routeLinks = false }
            for app in AppKind.allCases where URLHandlers.current(app.urlScheme) == "local.switchboard.app" { URLHandlers.set(app.urlScheme, to: app.bundleID) }
            print("Routing off. Links go straight to the apps again.")
        case "status":
            let c = try store.load()
            print("Routing: \(c.routeLinks ? "on" : "off")")
            for app in AppKind.allCases { print("  \(app.urlScheme):// → \(URLHandlers.current(app.urlScheme) ?? "none")") }
        default: throw SwitchboardError("Usage: switchboard routing [on|off|status]")
        }
    }

    static func tint(_ a: inout Arguments) throws {
        let action = a.positional() ?? "status"
        try a.finish()
        switch action {
        case "on": try store.update { $0.tintWindows = true }; print("Windows are outlined in their profile's color while the menu-bar app runs.")
        case "off": try store.update { $0.tintWindows = false }; print("Window outlines off.")
        case "status": print("Window outlines: \(try store.load().tintWindows ? "on" : "off")")
        default: throw SwitchboardError("Usage: switchboard tint [on|off|status]")
        }
    }

    static func loginItem(_ a: inout Arguments) throws {
        let service = SMAppService.mainApp
        let action = a.positional() ?? "status"
        try a.finish()
        switch action {
        case "on": try service.register(); print("Switchboard will start at login.")
        case "off": try service.unregister(); print("Switchboard will not start at login.")
        case "status": print("Login item: \(service.status == .enabled ? "on" : "off")")
        default: throw SwitchboardError("Usage: switchboard login-item [on|off|status]")
        }
    }

    static func doctor(_ a: inout Arguments) {
        let findings = Doctor.run(store: store, environment: ProcessInfo.processInfo.environment, thorough: a.flag("--thorough"))
        for f in findings { print("[\(f.level.rawValue)] \(f.message)") }
        if findings.contains(where: { $0.level == .fail }) { exit(1) }
    }

    static func openMenuBarApp() throws {
        let bundle = Exec.currentExecutable().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard bundle.pathExtension == "app" else { throw SwitchboardError("Run the installed Switchboard.app; this binary is not inside an app bundle.") }
        // Started from a terminal inside a Codex or Claude window, the menu-bar app would
        // otherwise keep that session's account folder for as long as it runs.
        ProfileEnvironment.detachFromCallerSession()
        _ = try Exec.run("/usr/bin/open", [bundle.path])
    }

    /// Used by the build script to draw Switchboard's own app icon.
    static func renderIcon(_ a: inout Arguments) throws {
        guard let out = a.option("--out") else { throw SwitchboardError("--out required") }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("switchboard-icon-\(SecureFS.randomHex(4))")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try IconRenderer.writeICNS(color: try Validator.normalizeColor(a.option("--color") ?? "#3E63DD"),
                                   symbol: a.option("--icon") ?? "rectangle.stack.fill", badge: a.option("--badge").flatMap(AppKind.init(rawValue:)),
                                   to: URL(fileURLWithPath: out), scratch: scratch)
    }
}

/// Minimal argument reader: options are `--name value`; anything else is positional.
struct Arguments {
    private var items: [String]
    init(_ items: [String]) { self.items = items }

    mutating func option(_ name: String) -> String? {
        guard let i = items.firstIndex(of: name), i + 1 < items.count else { return nil }
        let v = items[i + 1]
        guard !v.hasPrefix("--") else { return nil }
        items.removeSubrange(i...(i + 1))
        return v
    }

    mutating func flag(_ name: String) -> Bool {
        guard let i = items.firstIndex(of: name) else { return false }
        items.remove(at: i)
        return true
    }

    mutating func positional() -> String? {
        guard let i = items.firstIndex(where: { !$0.hasPrefix("--") }) else { return nil }
        return items.remove(at: i)
    }

    func finish() throws {
        if let extra = items.first { throw SwitchboardError("Unexpected argument \"\(extra)\".") }
    }
}
