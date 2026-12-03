import AppKit
import Darwin
import Foundation

public struct DoctorFinding {
    public enum Level: String { case ok = "ok", warn = "warn", fail = "FAIL" }
    public let level: Level
    public let message: String
}

public enum Doctor {
    public static func run(store: ConfigStore, environment env: [String: String], thorough: Bool) -> [DoctorFinding] {
        var out: [DoctorFinding] = []
        func add(_ l: DoctorFinding.Level, _ m: String) { out.append(DoctorFinding(level: l, message: m)) }
        let paths = store.paths

        let config: Config
        do { config = try store.load() } catch { add(.fail, error.localizedDescription); return out }
        add(.ok, "Config is valid: \(config.profiles.count) profile(s) in \(paths.config.path)")
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: "local.switchboard.app") {
            let inherited = ProcessArgs.environment(pid: running.processIdentifier).map(ProfileEnvironment.desktopScrubList(in:)) ?? []
            if !inherited.isEmpty {
                add(.ok, "The menu-bar app was started with another session's variables (\(inherited.joined(separator: ", "))); it drops them before opening any profile")
            }
        }
        checkMode(paths.base, expect: 0o700, add)
        checkMode(paths.config, expect: 0o600, add)

        for app in AppKind.allCases {
            do {
                let url = try AppLocator.locate(app, config: config)
                if thorough && !CodeSigning.verifyBundle(url, app: app, thorough: true) {
                    add(.fail, "\(app.displayName) at \(url.path) failed a full signature check (modified files?)")
                } else {
                    add(.ok, "\(app.displayName) app: \(url.path) (signed by team \(app.teamID)\(thorough ? ", all files verified" : ""))")
                }
            } catch { add(config.profiles(for: app).isEmpty ? .warn : .fail, error.localizedDescription) }

            let cli = Exec.which(app.cliCommand, path: env["PATH"])
            add(cli == nil ? .warn : .ok, cli.map { "\(app.cliCommand) CLI: \($0)" } ?? "\(app.cliCommand) CLI not found on PATH")
            for v in ProfileEnvironment.credentialOverrides(for: app, in: env) {
                add(.warn, "\(v) is set in this shell, so the \(app.cliCommand) CLI will use that key instead of the profile's sign-in")
            }

            for m in InstanceFinder.accountMismatches(app, config: config, paths: paths) {
                let standard = paths.home.appendingPathComponent("." + app.rawValue).path
                add(.fail, "\(m.profile.launcherName) (pid \(m.pid)) is running on \(m.found ?? standard) instead of \(m.expected ?? standard), so it shows another account. Quit that window and open \(m.profile.launcherName) again")
            }

            let handler = URLHandlers.current(app.urlScheme) ?? "none"
            let wantsRouting = config.routeLinks && config.profiles(for: app).count > 1
            if wantsRouting && handler != "local.switchboard.app" {
                add(.warn, "\(app.urlScheme):// links go to \(handler); open the Switchboard menu-bar app so it can route them")
            } else {
                add(.ok, "\(app.urlScheme):// links go to \(handler)")
            }
        }

        for p in config.profiles {
            let label = "\(p.launcherName) [\(p.id)]"
            if p.isDefault {
                add(.ok, "\(label): original account (\(paths.effectiveAccountHome(p).path))")
                if p.app == .claude { continue }
            }
            for dir in [paths.profileDir(p.id), paths.desktopDataDir(p), paths.accountHome(p)].compactMap({ $0 }) {
                if (try? dir.checkResourceIsReachable()) == true { checkMode(dir, expect: 0o700, add) }
            }
            if p.app == .codex, let home = paths.accountHome(p) {
                let auth = home.appendingPathComponent("auth.json")
                if (try? auth.checkResourceIsReachable()) == true {
                    checkMode(auth, expect: 0o600, add)
                    add(.warn, "\(label): sign-in is stored in auth.json (plain file). Set cli_auth_credentials_store = \"keyring\" in \(home.path)/config.toml and sign in again to move it to the Keychain")
                }
            }
            if let f = p.adoptedFolder { add(.ok, "\(label): uses ~/\(f)") }
            let launcher = LauncherBuilder.url(for: p, paths: paths)
            add(LauncherBuilder.ownerID(of: launcher) == p.id ? .ok : .warn,
                LauncherBuilder.ownerID(of: launcher) == p.id ? "\(label): launcher OK" : "\(label): launcher missing; run switchboard launchers")
        }
        return out
    }

    static func checkMode(_ url: URL, expect: mode_t, _ add: (DoctorFinding.Level, String) -> Void) {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { add(.warn, "\(url.path) is missing"); return }
        if (st.st_mode & S_IFMT) == S_IFLNK { add(.fail, "\(url.path) is a symbolic link"); return }
        if st.st_uid != getuid() { add(.fail, "\(url.path) is owned by another user"); return }
        let mode = st.st_mode & 0o777
        if mode & ~expect != 0 {
            add(.warn, "\(url.path) has mode \(String(mode, radix: 8)); expected \(String(expect, radix: 8)) (fix: chmod \(String(expect, radix: 8)) '\(url.path)')")
        }
    }
}
