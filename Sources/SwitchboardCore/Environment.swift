import Foundation

/// Environments and arguments for running a profile, in the desktop app or the terminal.
public enum ProfileEnvironment {
    /// Variables Switchboard owns. Inherited values are always dropped, so a stray CODEX_HOME in
    /// your shell can never send one profile's session to another account.
    public static let managedVariables = ["CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR", "CODEX_HOME"]

    /// Variables a Claude or Codex session sets for the programs it starts: its account folder,
    /// and pipes and identities that connect back to that one running app. Anything started
    /// from such a session (a terminal inside Codex, say) inherits them, and a profile launched
    /// with them would quietly attach to the other account.
    static let sessionPrefixes = ["CODEX_", "BROWSER_USE_", "NODE_REPL_", "SKY_"]
    /// Claude Code's own settings also start with CLAUDE_; those stay for the CLI, which only
    /// drops the account folders. Desktop launches drop the lot, as a Dock launch would.
    static let desktopOnlyPrefixes = ["CLAUDE_", "CLAUDECODE"]

    public static func isSessionVariable(_ name: String) -> Bool {
        managedVariables.contains(name) || sessionPrefixes.contains { name.hasPrefix($0) }
    }

    static func isDesktopScrubbed(_ name: String) -> Bool {
        isSessionVariable(name) || desktopOnlyPrefixes.contains { name.hasPrefix($0) }
            || AppKind.allCases.contains { $0.credentialOverrideVariables.contains(name) }
    }

    /// Inherited variables a desktop launch must drop so the app starts exactly as it would from
    /// the Dock: every session variable, plus API keys that would replace the profile's sign-in.
    public static func desktopScrubList(in env: [String: String]) -> [String] {
        env.keys.filter(isDesktopScrubbed).sorted()
    }

    /// Removes `desktopScrubList` from this process's own environment. NSWorkspace launches pass
    /// the caller's environment on to the new app (`OpenConfiguration.environment` can only add
    /// to it), so a launcher or menu-bar app started from inside another profile's session would
    /// otherwise hand that profile's CODEX_HOME or CLAUDE_CONFIG_DIR to every app it opens. That
    /// is fatal for the original accounts, which set no folder of their own.
    @discardableResult
    public static func detachFromCallerSession() -> [String] {
        let names = desktopScrubList(in: ProcessInfo.processInfo.environment)
        for name in names { unsetenv(name) }
        return names
    }

    public static func cli(for p: Profile, paths: Paths, inheriting env: [String: String]) -> [String: String] {
        // API keys are kept: setting one for the CLI can be deliberate, and `run` warns about it.
        let keys = Set(p.app.credentialOverrideVariables)
        var e = env.filter { !isSessionVariable($0.key) || keys.contains($0.key) }
        if let home = paths.accountHome(p) { e[p.app.homeVariable] = home.path }
        return e
    }

    /// Extra variables for the desktop app, added on top of a caller environment that
    /// `detachFromCallerSession` has already cleaned. This is the whole difference between profiles.
    public static func desktop(for p: Profile, paths: Paths) -> [String: String] {
        // The original-account app is launched exactly as you'd open it from the Dock.
        guard !p.isDefault, let home = paths.accountHome(p) else { return [:] }
        return [p.app.homeVariable: home.path]
    }

    public static func desktopArguments(for p: Profile, paths: Paths) -> [String] {
        guard let dir = paths.desktopDataDir(p) else { return [] }
        return ["--user-data-dir=\(dir.path)"]
    }

    /// Set variables that would make the CLI use an API key instead of the profile's login.
    public static func credentialOverrides(for app: AppKind, in env: [String: String]) -> [String] {
        app.credentialOverrideVariables.filter { !(env[$0] ?? "").isEmpty }
    }
}

public enum Shell {
    /// POSIX single-quote quoting; safe for any string.
    public static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Shell functions for profile shortcuts. Shortcut names are validated identifiers and every
    /// other value is quoted, so nothing from config.json is interpreted by the shell.
    public static func initScript(config: Config, executable: String) -> String {
        var lines = ["# Switchboard profile shortcuts. Load with: eval \"$(switchboard shell-init)\""]
        for p in config.profiles {
            guard let alias = p.alias, (try? Validator.validateAlias(alias, app: p.app)) != nil, (try? Validator.validateID(p.id)) != nil else { continue }
            lines.append("unalias \(alias) 2>/dev/null")
            // `function name` form: zsh and bash don't alias-expand it, so an existing alias with
            // the same name (expanded when this whole script is parsed) can't break the definition.
            lines.append("function \(alias) { \(quote(executable)) run \(quote(p.id)) -- \"$@\"; }")
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
