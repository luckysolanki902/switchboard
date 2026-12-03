import CryptoKit
import XCTest
@testable import SwitchboardCore

final class ValidationTests: XCTestCase {
    func profile(_ name: String = "Work", app: AppKind = .claude, id: String = "abc123", alias: String? = nil, isDefault: Bool = false) -> Profile {
        Profile(id: id, app: app, name: name, color: "#3366FF", symbol: "briefcase.fill", alias: alias, isDefault: isDefault)
    }

    func testAcceptsReasonableProfile() throws {
        try Validator.validate(Config(profiles: [profile(), profile("Work", app: .codex, id: "def456", alias: "codex-work")]))
    }

    func testRejectsUnsafeNames() {
        for bad in ["", " Work", "Work ", "../evil", "a/b", "a:b", ".hidden", "line\nbreak", "tab\there", String(repeating: "x", count: 41)] {
            XCTAssertThrowsError(try Validator.validate(profile(bad)), "accepted \(bad.debugDescription)")
        }
    }

    func testRejectsUnsafeIDs() {
        for bad in ["", "../x", "ABC", "-lead", "a b", "a/b", String(repeating: "a", count: 41)] {
            XCTAssertThrowsError(try Validator.validateID(bad), "accepted \(bad)")
        }
    }

    func testAliasesCannotInjectShell() {
        for bad in ["codex", "Work", "a;rm", "a b", "$(x)", "-x", "x-", "1abc", "a'b"] {
            XCTAssertThrowsError(try Validator.validateAlias(bad), "accepted \(bad)")
        }
        XCTAssertNoThrow(try Validator.validateAlias("claude-work_2"))
    }

    func testColors() throws {
        XCTAssertEqual(try Validator.normalizeColor("blue"), "#0090FF")
        XCTAssertEqual(try Validator.normalizeColor("#abcdef"), "#ABCDEF")
        XCTAssertEqual(try Validator.normalizeColor("abcdef"), "#ABCDEF")
        XCTAssertThrowsError(try Validator.normalizeColor("#abcdeg"))
        XCTAssertThrowsError(try Validator.normalizeColor("url(javascript:1)"))
    }

    func testConfigLevelRules() {
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [profile(id: "a"), profile(app: .codex, id: "a")])), "duplicate id")
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [profile("Work", id: "a"), profile("work", id: "b")])), "duplicate launcher name")
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [profile(id: "a", alias: "x"), profile("B", id: "b", alias: "x")])), "duplicate alias")
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [profile("A", id: "a", isDefault: true), profile("B", id: "b", isDefault: true)])), "two defaults")
        XCTAssertNoThrow(try Validator.validate(Config(profiles: [profile("A", id: "a", isDefault: true), profile("A", app: .codex, id: "b", isDefault: true)])))
        XCTAssertThrowsError(try Validator.validate(Config(appPaths: ["claude": "relative/Claude.app"])))
        XCTAssertThrowsError(try Validator.validate(Config(appPaths: ["claude": "/Applications/../tmp/Claude.app"])))
        XCTAssertThrowsError(try Validator.validate(Config(appPaths: ["evil": "/Applications/Claude.app"])))
        XCTAssertThrowsError(try Validator.validate(Config(version: 2)))
    }

    func testResolve() throws {
        let c = Config(profiles: [profile("Work", id: "a1", alias: "cw"), profile("Work", app: .codex, id: "b2"), profile("Home", id: "c3")])
        XCTAssertEqual(try ProfileOps.resolve("a1", in: c).id, "a1")
        XCTAssertEqual(try ProfileOps.resolve("cw", in: c).id, "a1")
        XCTAssertEqual(try ProfileOps.resolve("home", in: c).id, "c3")
        XCTAssertEqual(try ProfileOps.resolve("codex:work", in: c).id, "b2")
        XCTAssertEqual(try ProfileOps.resolve("Claude Work", in: c).id, "a1")
        XCTAssertThrowsError(try ProfileOps.resolve("work", in: c), "ambiguous")
        XCTAssertThrowsError(try ProfileOps.resolve("nope", in: c))
    }

    func testBootstrapAddsOneDefaultPerApp() throws {
        var c = Config()
        ProfileOps.bootstrap(&c)
        ProfileOps.bootstrap(&c)
        XCTAssertEqual(c.profiles.filter(\.isDefault).count, 2)
        try Validator.validate(c)
    }
}

final class URLPolicyTests: XCTestCase {
    func testAcceptsAppLinks() {
        XCTAssertEqual(URLPolicy.parse("codex://connector/oauth_callback?code=x&state=y")?.app, .codex)
        XCTAssertEqual(URLPolicy.parse("CLAUDE://claude.ai/login?token=x")?.app, .claude)
    }

    func testRejectsEverythingElse() {
        let bad = [
            "", "https://example.com", "javascript:alert(1)", "file:///etc/passwd", "claude:", "claude:///nohost",
            "codex://user:pw@host/x", "codex://host:8080/x", "codex://host/a b", "codex://host/a\nb", "codex://host/\u{0}",
            "codex://host/é", "codex://" + String(repeating: "a", count: URLPolicy.maxLength),
        ]
        for raw in bad { XCTAssertNil(URLPolicy.parse(raw), "accepted \(raw.prefix(40).debugDescription)") }
    }

    func testSignInLinksAlwaysNeedConfirmation() {
        let sensitive = [
            "codex://connector/oauth_callback?code=1", "claude://claude.ai/login", "claude://x/y?token=1",
            "claude://x/y#access_token=1", "codex://x/y?state=abc", "claude://magic-link/verify",
        ]
        for raw in sensitive { XCTAssertTrue(URLPolicy.isSensitive(URLPolicy.parse(raw)!.components), raw) }
        XCTAssertFalse(URLPolicy.isSensitive(URLPolicy.parse("claude://claude.ai/new?q=hello")!.components))
    }

    func testSummaryNeverShowsSecrets() {
        let s = URLPolicy.summary(URLPolicy.parse("codex://connector/oauth_callback?code=SECRET#frag")!.components)
        XCTAssertEqual(s, "codex://connector/oauth_callback")
    }
}

final class ProcessArgsTests: XCTestCase {
    func buffer(_ args: [String], exec: String = "/Applications/Claude.app/Contents/MacOS/Claude") -> [UInt8] {
        var b = withUnsafeBytes(of: Int32(args.count).littleEndian) { Array($0) }
        b += Array(exec.utf8) + [0, 0, 0, 0]
        for a in args { b += Array(a.utf8) + [0] }
        b += Array("PATH=/usr/bin".utf8) + [0] // environment follows argv and must be ignored
        return b
    }

    func testParsesExactArguments() {
        let args = ["/x/Claude", "--user-data-dir=/Users/me/Library/Application Support/Switchboard/profiles/ab/desktop", "--flag"]
        XCTAssertEqual(ProcessArgs.parse(buffer(args)), args)
    }

    func testRejectsTruncatedAndHostileBuffers() {
        XCTAssertNil(ProcessArgs.parse([1, 0]))
        XCTAssertNil(ProcessArgs.parse(Array(buffer(["a", "b"]).prefix(8))))
        XCTAssertNil(ProcessArgs.parse(withUnsafeBytes(of: Int32(-5).littleEndian) { Array($0) }))
    }

    func testReadsEnvironmentAfterArguments() {
        var b = buffer(["/x/Codex", "--flag"])
        b += Array("CODEX_HOME=/a/b=c".utf8) + [0] + Array("=bad".utf8) + [0] + Array("CODEX_HOME=/dup".utf8) + [0, 0] + Array("AFTER=end".utf8) + [0]
        let all = ProcessArgs.parseAll(b)
        XCTAssertEqual(all?.arguments, ["/x/Codex", "--flag"])
        XCTAssertEqual(all?.environment["CODEX_HOME"], "/a/b=c") // first wins, value keeps its "="
        XCTAssertEqual(all?.environment["PATH"], "/usr/bin")
        XCTAssertNil(all?.environment["AFTER"]) // nothing is read past the empty string
    }

    func testUserDataDirMatchingIsExact() {
        XCTAssertEqual(InstanceFinder.userDataDir(in: ["app", "--user-data-dir=/a/b"]), "/a/b")
        XCTAssertEqual(InstanceFinder.userDataDir(in: ["app", "--user-data-dir", "/a/b c"]), "/a/b c")
        XCTAssertNil(InstanceFinder.userDataDir(in: ["app", "--user-data-directory=/a"]))
        XCTAssertNil(InstanceFinder.userDataDir(in: ["app"]))
    }
}

final class EnvironmentTests: XCTestCase {
    let paths = Paths(base: URL(fileURLWithPath: "/sb"), home: URL(fileURLWithPath: "/home/me"))

    func testCLIEnvironmentReplacesInheritedHomes() {
        let p = Profile(id: "ab12", app: .codex, name: "Work", color: "#000000", symbol: "star.fill")
        let env = ProfileEnvironment.cli(for: p, paths: paths, inheriting: ["CODEX_HOME": "/elsewhere", "CLAUDE_CONFIG_DIR": "/x", "PATH": "/bin"])
        XCTAssertEqual(env["CODEX_HOME"], "/sb/profiles/ab12/codex")
        XCTAssertNil(env["CLAUDE_CONFIG_DIR"])
        XCTAssertEqual(env["PATH"], "/bin")
    }

    func testDefaultProfileUsesStandardFolders() {
        let p = Profile(id: "claude-main", app: .claude, name: "Main", color: "#000000", symbol: "star.fill", isDefault: true)
        let env = ProfileEnvironment.cli(for: p, paths: paths, inheriting: ["CLAUDE_CONFIG_DIR": "/stray"])
        XCTAssertNil(env["CLAUDE_CONFIG_DIR"])
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: p, paths: paths), [])
        XCTAssertEqual(paths.effectiveAccountHome(p).path, "/home/me/.claude")
    }

    func testDesktopLaunchArguments() {
        let p = Profile(id: "ab12", app: .claude, name: "Work", color: "#000000", symbol: "star.fill")
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: p, paths: paths), ["--user-data-dir=/sb/profiles/ab12/desktop"])
        XCTAssertEqual(ProfileEnvironment.desktop(for: p, paths: paths), ["CLAUDE_CONFIG_DIR": "/sb/profiles/ab12/claude"])
    }

    /// The menu-bar app was started from a terminal inside the second Codex profile, so it held
    /// that profile's CODEX_HOME; the original account (which sets nothing) opened on it.
    func testDesktopLaunchDropsAnotherSessionsAccount() {
        let inherited = [
            "CODEX_HOME": "/sb/profiles/other/codex", "CODEX_APP_TOOLS_PIPE_PATH": "/tmp/x.sock", "CODEX_SHELL": "1",
            "BROWSER_USE_ACCESS_PIPE_PATH": "/tmp/y", "CLAUDE_CONFIG_DIR": "/c", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDECODE": "1",
            "OPENAI_API_KEY": "k", "ANTHROPIC_API_KEY": "k", "PATH": "/bin", "HOME": "/home/me", "LANG": "en_US.UTF-8",
        ]
        let dropped = ProfileEnvironment.desktopScrubList(in: inherited)
        XCTAssertEqual(Set(dropped), Set(inherited.keys).subtracting(["PATH", "HOME", "LANG"]))
        let main = Profile(id: "codex-main", app: .codex, name: "Main", color: "#000000", symbol: "star.fill", isDefault: true)
        XCTAssertEqual(ProfileEnvironment.desktop(for: main, paths: paths), [:])
    }

    func testDetachRemovesVariablesFromThisProcess() {
        setenv("CODEX_HOME", "/sb/profiles/other/codex", 1)
        setenv("SWITCHBOARD_TEST_KEEP", "1", 1)
        defer { unsetenv("SWITCHBOARD_TEST_KEEP") }
        XCTAssertTrue(ProfileEnvironment.detachFromCallerSession().contains("CODEX_HOME"))
        XCTAssertNil(ProcessInfo.processInfo.environment["CODEX_HOME"])
        XCTAssertNil(getenv("CODEX_HOME"))
        XCTAssertEqual(ProcessInfo.processInfo.environment["SWITCHBOARD_TEST_KEEP"], "1")
    }

    func testCLIDropsSessionPipesButKeepsSettingsAndKeys() {
        let p = Profile(id: "codex-main", app: .codex, name: "Main", color: "#000000", symbol: "star.fill", isDefault: true)
        let env = ProfileEnvironment.cli(for: p, paths: paths, inheriting: [
            "CODEX_HOME": "/x", "CODEX_APP_TOOLS_PIPE_PATH": "/tmp/s", "CODEX_API_KEY": "k", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "9", "PATH": "/bin",
        ])
        XCTAssertEqual(env, ["CODEX_API_KEY": "k", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "9", "PATH": "/bin"])
    }

    func testDetectsInstanceOnTheWrongAccount() {
        let main = Profile(id: "codex-main", app: .codex, name: "Personal", color: "#000000", symbol: "star.fill", isDefault: true)
        let two = Profile(id: "ab12", app: .codex, name: "2", color: "#000000", symbol: "star.fill")
        let m = InstanceFinder.mismatch(main, environment: ["CODEX_HOME": "/sb/profiles/ab12/codex"], paths: paths, pid: 7)
        XCTAssertEqual(m?.found, "/sb/profiles/ab12/codex")
        XCTAssertNil(m?.expected)
        XCTAssertNil(InstanceFinder.mismatch(main, environment: ["PATH": "/bin"], paths: paths, pid: 7))
        XCTAssertNil(InstanceFinder.mismatch(main, environment: ["CODEX_HOME": ""], paths: paths, pid: 7))
        XCTAssertNil(InstanceFinder.mismatch(two, environment: ["CODEX_HOME": "/sb/profiles/ab12/codex/"], paths: paths, pid: 8))
        XCTAssertNotNil(InstanceFinder.mismatch(two, environment: [:], paths: paths, pid: 8))
    }

    func testCredentialOverrideWarning() {
        XCTAssertEqual(ProfileEnvironment.credentialOverrides(for: .claude, in: ["ANTHROPIC_API_KEY": "k", "OPENAI_API_KEY": "k"]), ["ANTHROPIC_API_KEY"])
        XCTAssertEqual(ProfileEnvironment.credentialOverrides(for: .codex, in: ["OPENAI_API_KEY": ""]), [])
    }

    func testShellQuoting() {
        XCTAssertEqual(Shell.quote("it's"), "'it'\\''s'")
        XCTAssertEqual(Shell.quote(""), "''")
        let c = Config(profiles: [Profile(id: "ab12", app: .claude, name: "W", color: "#000000", symbol: "star.fill", alias: "claude-work")])
        let script = Shell.initScript(config: c, executable: "/Apps/Switch board/it's")
        XCTAssertTrue(script.contains("function claude-work { '/Apps/Switch board/it'\\''s' run 'ab12' -- \"$@\"; }"))
    }

    func testClaudeKeychainNameMatchesClaudeCode() {
        // Same formula as Claude Code: sha256 of the NFC config path, first 8 hex characters.
        let dir = "/Users/me/Library/Application Support/Switchboard/profiles/ab12/claude"
        let hex = SHA256.hash(data: Data(dir.utf8)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(ClaudeKeychain.serviceName(configDir: dir), "Claude Code-credentials-" + hex.prefix(8))
    }
}

final class SecureFSTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbtest-\(SecureFS.randomHex(6))")
        try SecureFS.ensurePrivateDir(dir)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func mode(_ url: URL) -> mode_t {
        var st = stat()
        lstat(url.path, &st)
        return st.st_mode & 0o777
    }

    func testPrivateWritesAreAtomicAnd0600() throws {
        let f = dir.appendingPathComponent("c.json")
        try SecureFS.writePrivateFile(f, Data("one".utf8))
        try SecureFS.writePrivateFile(f, Data("two".utf8))
        XCTAssertEqual(try SecureFS.readPrivateFile(f), Data("two".utf8))
        XCTAssertEqual(mode(f), 0o600)
        XCTAssertEqual(mode(dir), 0o700)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["c.json"], "no temp files left behind")
    }

    func testRefusesSymlinksAndLooseFiles() throws {
        let real = dir.appendingPathComponent("real")
        try SecureFS.writePrivateFile(real, Data("x".utf8))
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        XCTAssertThrowsError(try SecureFS.readPrivateFile(link))
        chmod(real.path, 0o666)
        XCTAssertThrowsError(try SecureFS.readPrivateFile(real))
        XCTAssertNil(try SecureFS.readPrivateFile(dir.appendingPathComponent("missing")))
    }

    func testTightensLooseDirectoriesAndRefusesLinkedOnes() throws {
        let loose = dir.appendingPathComponent("loose")
        try FileManager.default.createDirectory(at: loose, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o777])
        try SecureFS.ensurePrivateDir(loose)
        XCTAssertEqual(mode(loose), 0o700)
        let linked = dir.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: loose)
        XCTAssertThrowsError(try SecureFS.ensurePrivateDir(linked))
    }

    func testConfigStoreRoundTripAndRejectsInvalidChanges() throws {
        let store = ConfigStore(paths: Paths(base: dir.appendingPathComponent("base"), home: dir))
        XCTAssertEqual(try store.load(), Config())
        try store.update { ProfileOps.bootstrap(&$0) }
        XCTAssertEqual(try store.load().profiles.count, 2)
        XCTAssertThrowsError(try store.update { $0.profiles[0].name = "../../x" })
        XCTAssertEqual(try store.load().profiles.count, 2, "invalid change must not be written")
        try Data("{not json".utf8).write(to: store.paths.config)
        chmod(store.paths.config.path, 0o600)
        XCTAssertThrowsError(try store.load())
    }

    func testFileAuthSurvivesLaterProfilePreparation() throws {
        let paths = Paths(base: dir.appendingPathComponent("base"), home: dir)
        let profile = Profile(id: "abc123", app: .codex, name: "Work", color: "#000000", symbol: "star.fill")
        let accountHome = try XCTUnwrap(paths.accountHome(profile))
        let toml = accountHome.appendingPathComponent("config.toml")
        try ProfileOps.prepareFolders(for: profile, paths: paths, codexKeyring: false)
        let customSettings = try String(contentsOf: toml) + "model = \"example\"\n"
        try SecureFS.writePrivateFile(toml, Data(customSettings.utf8))

        try ProfileOps.prepareFolders(for: profile, paths: paths)

        XCTAssertTrue(customSettings.contains("cli_auth_credentials_store = \"file\""))
        XCTAssertEqual(try String(contentsOf: toml), customSettings)
        XCTAssertEqual(mode(toml), 0o600)
    }

    func testDeleteDataOnlyTouchesTheProfileFolder() throws {
        let paths = Paths(base: dir.appendingPathComponent("base"), home: dir)
        let p = Profile(id: "ab12", app: .codex, name: "W", color: "#000000", symbol: "star.fill")
        try ProfileOps.prepareFolders(for: p, paths: paths)
        let toml = paths.accountHome(p)!.appendingPathComponent("config.toml")
        XCTAssertTrue(try String(contentsOf: toml).contains("cli_auth_credentials_store = \"keyring\""))
        XCTAssertEqual(mode(paths.accountHome(p)!), 0o700)
        let keep = paths.profilesDir.appendingPathComponent("other")
        try SecureFS.ensurePrivateDir(keep)
        try ProfileOps.deleteData(for: p, paths: paths)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.profileDir(p.id).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        var def = p
        def.isDefault = true
        XCTAssertThrowsError(try ProfileOps.deleteData(for: def, paths: paths))
    }
}

final class IconTests: XCTestCase {
    func testRendersEverySymbolAtRequestedSize() throws {
        for s in SymbolCatalog.all {
            XCTAssertNotNil(NSImage(systemSymbolName: s, accessibilityDescription: nil), "missing SF Symbol \(s)")
        }
        let data = try XCTUnwrap(IconRenderer.png(color: "#F5D90A", symbol: "star.fill", badge: .codex, pixels: 64))
        XCTAssertEqual(NSBitmapImageRep(data: data)?.pixelsWide, 64)
        XCTAssertEqual(IconRenderer.hex(from: IconRenderer.color(fromHex: "#12A594")), "#12A594")
    }
}

final class LauncherTests: XCTestCase {
    func testBuildsSignedLauncherAndHandlesRenames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sblaunch-\(SecureFS.randomHex(6))")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(base: root.appendingPathComponent("base"), home: root)
        var p = Profile(id: "ab12", app: .claude, name: "Work", color: "#0090FF", symbol: "briefcase.fill")
        let first = try LauncherBuilder.build(for: p, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true"))
        XCTAssertEqual(first.lastPathComponent, "Claude Work.app")
        XCTAssertEqual(LauncherBuilder.ownerID(of: first), "ab12")
        XCTAssertEqual(try Exec.run("/usr/bin/codesign", ["--verify", "--strict", first.path], allowFailure: true).status, 0)

        p.name = "Job \"<x>\" & co"
        let renamed = try LauncherBuilder.build(for: p, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "old launcher retired on rename")
        let info = try XCTUnwrap(NSDictionary(contentsOf: renamed.appendingPathComponent("Contents/Info.plist")))
        XCTAssertEqual(info["CFBundleName"] as? String, "Claude Job \"<x>\" & co")

        // Never overwrites an app it didn't make.
        let foreign = paths.launchersDir.appendingPathComponent("Claude Other.app")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        p.name = "Other"
        XCTAssertThrowsError(try LauncherBuilder.build(for: p, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true")))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))

        LauncherBuilder.sweep(config: Config(), paths: paths)
        XCTAssertEqual(LauncherBuilder.existing(paths: paths).count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path), "sweep leaves foreign apps alone")
    }
}

final class AdoptedFolderTests: XCTestCase {
    func testAdoptedFolderRules() {
        XCTAssertNoThrow(try Validator.validateAdoptedFolder(".claude2", app: .claude))
        XCTAssertNoThrow(try Validator.validateAdoptedFolder(".codex-work", app: .codex))
        for bad in [".codex2", "claude2", ".claude2/../.ssh", ".claude/x", "../.claude2", "/Users/x/.claude2", ".claude 2", ".claude.."] {
            XCTAssertThrowsError(try Validator.validateAdoptedFolder(bad, app: .claude), bad)
        }
    }

    func testAdoptedProfileUsesFolderInPlaceAndIsNeverDeleted() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sbadopt-\(SecureFS.randomHex(6))")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(base: root.appendingPathComponent("base"), home: root)
        let existing = root.appendingPathComponent(".claude2")
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try Data("history".utf8).write(to: existing.appendingPathComponent("keep.txt"))
        let p = Profile(id: "ab12", app: .claude, name: "2", color: "#000000", symbol: "star.fill", alias: "claude2", adoptedFolder: ".claude2")
        try Validator.validate(Config(profiles: [p]))
        XCTAssertEqual(paths.accountHome(p)?.path, existing.path)
        XCTAssertEqual(ProfileEnvironment.cli(for: p, paths: paths, inheriting: [:])["CLAUDE_CONFIG_DIR"], existing.path)
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: p, paths: paths), ["--user-data-dir=\(paths.profileDir("ab12").path)/desktop"])
        try ProfileOps.prepareFolders(for: p, paths: paths)
        try ProfileOps.deleteData(for: p, paths: paths)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.appendingPathComponent("keep.txt").path), "adopted folder survives deletion")
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [p, Profile(id: "cd34", app: .claude, name: "3", color: "#000000", symbol: "star.fill", adoptedFolder: ".claude2")])))
    }
}

final class ShellInitIntegrationTests: XCTestCase {
    /// Regression: an existing alias with the same name used to break the eval in zsh.
    func testOverridesExistingAliasInZshAndBash() throws {
        let c = Config(profiles: [Profile(id: "ab12", app: .claude, name: "W", color: "#000000", symbol: "star.fill", alias: "claude2")])
        let script = Shell.initScript(config: c, executable: "/bin/echo")
        for shell in ["/bin/zsh", "/bin/bash"] {
            let prelude = shell == "/bin/bash" ? "shopt -s expand_aliases; " : ""
            let cmd = "\(prelude)alias claude2='echo OLD'\neval \(Shell.quote(script))\nclaude2 hi"
            let r = try Exec.run(shell, ["-c", cmd], allowFailure: true)
            XCTAssertEqual(r.status, 0, shell)
            XCTAssertEqual(r.output.trimmingCharacters(in: .whitespacesAndNewlines), "run ab12 -- hi", shell)
        }
    }
}

final class SwappedAccountsTests: XCTestCase {
    /// The original app holds the personal desktop login while ~/.claude2 holds the personal
    /// terminal login, and the second app instance uses the stock ~/.claude for its terminal.
    func testDesktopAndTerminalAccountsChosenIndependently() throws {
        let paths = Paths(base: URL(fileURLWithPath: "/sb"), home: URL(fileURLWithPath: "/home/me"))
        let personal = Profile(id: "claude-main", app: .claude, name: "Personal", color: "#8E4EC6", symbol: "house.fill", alias: "claude", isDefault: true, adoptedFolder: ".claude2")
        let blitzit = Profile(id: "ab12", app: .claude, name: "Blitzit", color: "#D97757", symbol: "briefcase.fill", alias: "claude2", adoptedFolder: ".claude")
        try Validator.validate(Config(profiles: [personal, blitzit]))

        XCTAssertEqual(ProfileEnvironment.cli(for: personal, paths: paths, inheriting: [:])["CLAUDE_CONFIG_DIR"], "/home/me/.claude2")
        XCTAssertEqual(ProfileEnvironment.desktop(for: personal, paths: paths), [:], "original app launched untouched")
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: personal, paths: paths), [])

        XCTAssertNil(ProfileEnvironment.cli(for: blitzit, paths: paths, inheriting: ["CLAUDE_CONFIG_DIR": "/x"])["CLAUDE_CONFIG_DIR"], "stock folder means unset")
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: blitzit, paths: paths), ["--user-data-dir=/sb/profiles/ab12/desktop"])
        XCTAssertEqual(ProfileEnvironment.desktop(for: blitzit, paths: paths), [:])

        // Two profiles can't both claim the stock folder.
        var clash = blitzit
        clash.adoptedFolder = nil
        XCTAssertNoThrow(try Validator.validate(Config(profiles: [personal, clash])))
        var personalStock = personal
        personalStock.adoptedFolder = nil
        XCTAssertThrowsError(try Validator.validate(Config(profiles: [personalStock, blitzit])))
        XCTAssertThrowsError(try Validator.validateAlias("claude", app: .codex))
        XCTAssertNoThrow(try Validator.validateAlias("claude", app: .claude))
    }
}

final class OriginalAccountLauncherTests: XCTestCase {
    func testOriginalCodexAccountGetsItsOwnLauncher() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sbcodex-\(SecureFS.randomHex(6))")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(base: root.appendingPathComponent("base"), home: root)
        let personal = Profile(id: "codex-main", app: .codex, name: "Personal", color: "#8E4EC6", symbol: "house.fill", isDefault: true)
        let second = Profile(id: "second", app: .codex, name: "2", color: "#30A46C", symbol: "2.circle.fill")

        let launcher = try XCTUnwrap(LauncherBuilder.sync(for: personal, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true")))
        let secondLauncher = try XCTUnwrap(LauncherBuilder.sync(for: second, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true")))
        XCTAssertEqual(launcher.lastPathComponent, "Codex Personal.app")
        XCTAssertEqual(LauncherBuilder.ownerID(of: launcher), personal.id)
        XCTAssertEqual(LauncherBuilder.ownerID(of: secondLauncher), second.id)
        XCTAssertNotEqual(launcher, secondLauncher)
        XCTAssertEqual(ProfileEnvironment.desktopArguments(for: personal, paths: paths), [])
        XCTAssertEqual(ProfileEnvironment.desktop(for: personal, paths: paths), [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.profileDir(personal.id).path), "the launcher must not create or migrate account data")
    }

    func testOriginalAccountProfilesGetNoLauncher() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sbsync-\(SecureFS.randomHex(6))")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = Paths(base: root.appendingPathComponent("base"), home: root)
        var p = Profile(id: "claude-main", app: .claude, name: "Personal", color: "#8E4EC6", symbol: "house.fill")
        XCTAssertNotNil(try LauncherBuilder.sync(for: p, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true")))
        p.isDefault = true
        XCTAssertNil(try LauncherBuilder.sync(for: p, paths: paths, executable: URL(fileURLWithPath: "/usr/bin/true")))
        XCTAssertTrue(LauncherBuilder.existing(paths: paths).isEmpty, "the old launcher is removed")
    }
}

final class WindowGeometryTests: XCTestCase {
    func testKeepsOnlyDocumentWindows() {
        func w(_ layer: Int, _ alpha: Double, _ wd: CGFloat, _ h: CGFloat) -> ServerWindow {
            ServerWindow(id: 1, pid: 2, layer: layer, alpha: alpha, bounds: CGRect(x: 0, y: 0, width: wd, height: h))
        }
        XCTAssertTrue(WindowGeometry.isMainWindow(w(0, 1, 1200, 800)))
        XCTAssertFalse(WindowGeometry.isMainWindow(w(101, 1, 1200, 800)), "menus and popups")
        XCTAssertFalse(WindowGeometry.isMainWindow(w(0, 0, 1200, 800)), "invisible helper")
        XCTAssertFalse(WindowGeometry.isMainWindow(w(0, 1, 200, 30)), "tooltip")
    }

    func testFlipsToAppKitCoordinates() {
        let r = WindowGeometry.appKitRect(CGRect(x: 10, y: 30, width: 100, height: 50), primaryHeight: 1000)
        XCTAssertEqual(r, CGRect(x: 10, y: 920, width: 100, height: 50))
    }

    func testParsesWindowServerInfo() {
        let info: [String: Any] = [
            kCGWindowNumber as String: CGWindowID(42), kCGWindowOwnerPID as String: pid_t(7), kCGWindowLayer as String: 0,
            kCGWindowBounds as String: CGRect(x: 1, y: 2, width: 300, height: 200).dictionaryRepresentation as NSDictionary,
        ]
        XCTAssertEqual(ServerWindow(info: info), ServerWindow(id: 42, pid: 7, layer: 0, alpha: 1, bounds: CGRect(x: 1, y: 2, width: 300, height: 200)))
        XCTAssertNil(ServerWindow(info: [:]))
    }

    func testOldConfigsTintWindowsByDefault() throws {
        let c = try JSONDecoder().decode(Config.self, from: Data(#"{"version":1,"profiles":[]}"#.utf8))
        XCTAssertTrue(c.tintWindows)
    }
}
