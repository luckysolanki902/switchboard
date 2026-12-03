import AppKit
import CoreServices
import Darwin
import Foundation
import Security

/// Runs a program by absolute path with an argument list. Never goes through a shell.
public enum Exec {
    @discardableResult
    public static func run(_ path: String, _ args: [String], allowFailure: Bool = false) throws -> (status: Int32, output: String) {
        precondition(path.hasPrefix("/"), "Exec requires an absolute path")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if !allowFailure && p.terminationStatus != 0 {
            throw SwitchboardError("\((path as NSString).lastPathComponent) failed (exit \(p.terminationStatus)).")
        }
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Absolute path of the running executable, with symlinks resolved.
    public static func currentExecutable() -> URL {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buf = [CChar](repeating: 0, count: Int(size) + 1)
        if _NSGetExecutablePath(&buf, &size) == 0, let real = realpath(buf, nil) {
            defer { free(real) }
            return URL(fileURLWithPath: String(cString: real))
        }
        return Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    }

    /// Looks up a command on PATH, returning an absolute path to an executable regular file.
    public static func which(_ command: String, path: String?) -> String? {
        for dir in (path ?? "/usr/bin:/bin").split(separator: ":") where dir.hasPrefix("/") {
            let candidate = "\(dir)/\(command)"
            var st = stat()
            if stat(candidate, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, access(candidate, X_OK) == 0 { return candidate }
        }
        return nil
    }
}

/// Reads another process's exact argv, so a running app can be matched to a profile by its
/// --user-data-dir argument instead of by searching `ps` output text.
public enum ProcessArgs {
    public static func arguments(pid: pid_t) -> [String]? { read(pid: pid)?.arguments }

    /// The environment the process was started with (later setenv calls inside it don't show).
    public static func environment(pid: pid_t) -> [String: String]? { read(pid: pid)?.environment }

    static func read(pid: pid_t) -> (arguments: [String], environment: [String: String])? {
        var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
        var argmax: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctl(&mib, 2, &argmax, &size, nil, 0) == 0, argmax > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: Int(argmax))
        var length = buffer.count
        mib = [CTL_KERN, KERN_PROCARGS2, pid]
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return nil }
        return parseAll(Array(buffer.prefix(length)))
    }

    /// KERN_PROCARGS2 layout: Int32 argc, executable path, NUL padding, then argc strings.
    public static func parse(_ b: [UInt8]) -> [String]? { parseAll(b)?.arguments }

    /// Arguments plus the NUL-separated NAME=value strings that follow them.
    public static func parseAll(_ b: [UInt8]) -> (arguments: [String], environment: [String: String])? {
        guard b.count >= 4 else { return nil }
        let argc = Int(Int32(littleEndian: b.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }))
        guard (0...65_536).contains(argc) else { return nil }
        var i = 4
        while i < b.count && b[i] != 0 { i += 1 }
        while i < b.count && b[i] == 0 { i += 1 }
        var args: [String] = []
        args.reserveCapacity(argc)
        while args.count < argc && i < b.count {
            let start = i
            while i < b.count && b[i] != 0 { i += 1 }
            args.append(String(decoding: b[start..<i], as: UTF8.self))
            i += 1
        }
        guard args.count == argc else { return nil }
        var env: [String: String] = [:]
        while i < b.count {
            let start = i
            while i < b.count && b[i] != 0 { i += 1 }
            if i == start { break } // an empty string ends the list
            let entry = String(decoding: b[start..<i], as: UTF8.self)
            if let eq = entry.firstIndex(of: "="), eq != entry.startIndex, env[String(entry[..<eq])] == nil {
                env[String(entry[..<eq])] = String(entry[entry.index(after: eq)...])
            }
            i += 1
        }
        return (args, env)
    }
}

public enum CodeSigning {
    static func requirement(for app: AppKind) -> SecRequirement? {
        let text = "anchor apple generic and identifier \"\(app.bundleID)\" and certificate leaf[subject.OU] = \"\(app.teamID)\""
        var req: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &req) == errSecSuccess ? req : nil
    }

    /// Checks an app bundle on disk is the vendor's signed app. `thorough` also hashes every
    /// resource file, which takes several seconds for large apps.
    public static func verifyBundle(_ url: URL, app: AppKind, thorough: Bool = false) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code, let req = requirement(for: app) else { return false }
        let flags = thorough ? SecCSFlags(rawValue: 0) : SecCSFlags(rawValue: UInt32(kSecCSDoNotValidateResources))
        return SecStaticCodeCheckValidity(code, flags, req) == errSecSuccess
    }

    /// Checks a running process is the vendor's signed app before it is sent a sign-in link.
    public static func verifyProcess(pid: pid_t, app: AppKind) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: NSNumber(value: pid)] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code, let req = requirement(for: app) else { return false }
        return SecCodeCheckValidity(code, [], req) == errSecSuccess
    }
}

public enum AppLocator {
    /// Finds the vendor app and confirms its bundle id and signature.
    public static func locate(_ app: AppKind, config: Config) throws -> URL {
        let url: URL
        if let override = config.appPaths[app.rawValue] {
            url = URL(fileURLWithPath: override)
        } else if let found = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) {
            url = found
        } else {
            throw SwitchboardError("\(app.displayName) is not installed. Install the official \(app.displayName) app first.")
        }
        guard Bundle(url: url)?.bundleIdentifier == app.bundleID else {
            throw SwitchboardError("\(url.path) is not the \(app.displayName) app.")
        }
        guard CodeSigning.verifyBundle(url, app: app) else {
            throw SwitchboardError("\(url.path) is not signed by the \(app.displayName) developer; refusing to launch it.")
        }
        return url
    }
}

public struct InstanceMap {
    /// Profile id to its single running instance.
    public var byProfile: [String: NSRunningApplication] = [:]
    /// Profiles with more than one matching process. Never routed to, to avoid guessing.
    public var ambiguous: Set<String> = []
    /// Instances of the app that don't belong to any profile.
    public var unmanaged: [NSRunningApplication] = []
}

public enum InstanceFinder {
    public static func userDataDir(in args: [String]) -> String? {
        for (i, a) in args.enumerated() {
            if a.hasPrefix("--user-data-dir=") { return String(a.dropFirst("--user-data-dir=".count)) }
            if a == "--user-data-dir", i + 1 < args.count { return args[i + 1] }
        }
        return nil
    }

    public static func scan(_ app: AppKind, config: Config, paths: Paths) -> InstanceMap {
        let profiles = config.profiles(for: app)
        var hits: [String: [NSRunningApplication]] = [:]
        var map = InstanceMap()
        for running in NSWorkspace.shared.runningApplications where running.bundleIdentifier == app.bundleID && !running.isTerminated {
            guard let args = ProcessArgs.arguments(pid: running.processIdentifier) else { map.unmanaged.append(running); continue }
            let match: Profile?
            if let dir = userDataDir(in: args) {
                let wanted = URL(fileURLWithPath: dir).standardizedFileURL.path
                match = profiles.first { paths.desktopDataDir($0)?.standardizedFileURL.path == wanted }
            } else {
                match = profiles.first { $0.isDefault }
            }
            if let match { hits[match.id, default: []].append(running) } else { map.unmanaged.append(running) }
        }
        for (id, apps) in hits {
            if apps.count == 1 { map.byProfile[id] = apps[0] } else { map.ambiguous.insert(id) }
        }
        return map
    }
}

/// A running app whose account folder isn't the one its profile should use, usually because it
/// was opened by something that had inherited another profile's environment.
public struct AccountMismatch {
    public let profile: Profile
    public let pid: pid_t
    /// What the process has for the profile's home variable (nil: unset).
    public let found: String?
    /// What Switchboard would give it (nil: unset, the app's standard folder).
    public let expected: String?
}

extension InstanceFinder {
    public static func accountMismatches(_ app: AppKind, config: Config, paths: Paths) -> [AccountMismatch] {
        let map = scan(app, config: config, paths: paths)
        return map.byProfile.sorted { $0.key < $1.key }.compactMap { id, running in
            guard let p = config.profiles.first(where: { $0.id == id }),
                  let env = ProcessArgs.environment(pid: running.processIdentifier) else { return nil }
            return mismatch(p, environment: env, paths: paths, pid: running.processIdentifier)
        }
    }

    public static func mismatch(_ p: Profile, environment env: [String: String], paths: Paths, pid: pid_t) -> AccountMismatch? {
        func norm(_ s: String?) -> String? {
            guard let s, !s.isEmpty else { return nil }
            return URL(fileURLWithPath: s).standardizedFileURL.path
        }
        let expected = norm(ProfileEnvironment.desktop(for: p, paths: paths)[p.app.homeVariable])
        let found = norm(env[p.app.homeVariable])
        return found == expected ? nil : AccountMismatch(profile: p, pid: pid, found: found, expected: expected)
    }
}

public enum DesktopLauncher {
    /// Brings the profile's window forward, or starts a new instance of the app for it.
    public static func open(_ p: Profile, config: Config, paths: Paths, completion: @escaping (Error?) -> Void) {
        let map = InstanceFinder.scan(p.app, config: config, paths: paths)
        if map.ambiguous.contains(p.id) {
            completion(SwitchboardError("More than one instance matches \(p.launcherName). Close the extra instances, then try again."))
            return
        }
        if let running = map.byProfile[p.id] {
            if let env = ProcessArgs.environment(pid: running.processIdentifier),
               InstanceFinder.mismatch(p, environment: env, paths: paths, pid: running.processIdentifier) != nil {
                completion(SwitchboardError("\(p.launcherName) is running with a different account folder. Quit that window and open this profile again."))
                return
            }
            WindowFocus.bringToFront(running)
            completion(nil)
            return
        }
        let appURL: URL
        do {
            appURL = try AppLocator.locate(p.app, config: config)
            try ProfileOps.prepareFolders(for: p, paths: paths)
        } catch {
            completion(error)
            return
        }
        // The new app inherits this process's environment; drop any other profile's account.
        ProfileEnvironment.detachFromCallerSession()
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        cfg.activates = true
        cfg.addsToRecentItems = false
        cfg.arguments = ProfileEnvironment.desktopArguments(for: p, paths: paths)
        cfg.environment = ProfileEnvironment.desktop(for: p, paths: paths)
        NSWorkspace.shared.openApplication(at: appURL, configuration: cfg) { _, error in
            completion(error.map { SwitchboardError("Could not open \(p.launcherName): \($0.localizedDescription)") })
        }
    }

    /// Blocking variant for the CLI and launchers.
    public static func openAndWait(_ p: Profile, config: Config, paths: Paths) throws {
        let done = DispatchSemaphore(value: 0)
        var result: Error?
        open(p, config: config, paths: paths) { result = $0; done.signal() }
        let deadline = DispatchTime.now() + .seconds(20)
        while done.wait(timeout: .now() + 0.05) == .timedOut {
            guard DispatchTime.now() < deadline else {
                throw SwitchboardError("Timed out waiting for macOS to open \(p.launcherName). Check whether its window opened before retrying.")
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        if let result { throw result }
    }
}

public enum URLPolicy {
    public static let maxLength = 32 * 1024

    /// Accepts only claude:// and codex:// links with a host, no credentials or port, and no
    /// raw whitespace or control characters.
    public static func parse(_ raw: String) -> (app: AppKind, components: URLComponents)? {
        guard !raw.isEmpty, raw.utf8.count <= maxLength,
              raw.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }),
              let c = URLComponents(string: raw),
              let scheme = c.scheme?.lowercased(), let app = AppKind(rawValue: scheme),
              c.user == nil, c.password == nil, c.port == nil,
              let host = c.host, !host.isEmpty else { return nil }
        return (app, c)
    }

    /// Sign-in style links are always confirmed by you, even with one instance running, so a web
    /// page can't silently push someone else's login into one of your apps.
    public static func isSensitive(_ c: URLComponents) -> Bool {
        let place = ((c.host ?? "") + c.path).lowercased()
        let words = ["auth", "login", "callback", "token", "sso", "magic", "verify", "session", "code"]
        if words.contains(where: place.contains) { return true }
        let keys = ["code", "token", "access_token", "id_token", "refresh_token", "state", "nonce", "session", "ticket", "otp", "key"]
        if (c.queryItems ?? []).contains(where: { keys.contains($0.name.lowercased()) }) { return true }
        return !(c.fragment ?? "").isEmpty
    }

    /// A display version without query or fragment, which may hold secrets.
    public static func summary(_ c: URLComponents) -> String {
        let s = "\(c.scheme ?? "")://\(c.host ?? "")\(c.path)"
        return s.count > 80 ? String(s.prefix(77)) + "…" : s
    }
}

public enum URLDelivery {
    /// Sends the link to one exact process (by pid) with the standard "get URL" Apple event,
    /// after confirming that process is the vendor-signed app.
    public static func deliver(_ raw: String, to running: NSRunningApplication, app: AppKind) throws {
        guard !running.isTerminated else { throw SwitchboardError("That \(app.displayName) window has closed.") }
        guard CodeSigning.verifyProcess(pid: running.processIdentifier, app: app) else {
            throw SwitchboardError("The receiving process is not the signed \(app.displayName) app; the link was not sent.")
        }
        let gurl: UInt32 = 0x4755_524C // 'GURL': kInternetEventClass and kAEGetURL
        let directObject: UInt32 = 0x2D2D_2D2D // '----': keyDirectObject
        let event = NSAppleEventDescriptor(
            eventClass: gurl, eventID: gurl,
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: running.processIdentifier),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: raw), forKeyword: directObject)
        do {
            _ = try event.sendEvent(options: [.waitForReply], timeout: 10)
        } catch let error as NSError where error.code == -1743 {
            throw SwitchboardError("macOS blocked the hand-off. Allow Switchboard to control \(app.displayName) in System Settings › Privacy & Security › Automation.")
        } catch {
            throw SwitchboardError("Could not reach \(app.displayName): \(error.localizedDescription). The link was not sent anywhere else.")
        }
        WindowFocus.bringToFront(running)
    }
}

/// Which app macOS gives claude:// and codex:// links to.
public enum URLHandlers {
    public static func current(_ scheme: String) -> String? {
        LSCopyDefaultHandlerForURLScheme(scheme as CFString)?.takeRetainedValue() as String?
    }

    @discardableResult
    public static func set(_ scheme: String, to bundleID: String) -> Bool {
        LSSetDefaultHandlerForURLScheme(scheme as CFString, bundleID as CFString) == noErr
    }
}

public enum WindowFocus {
    /// Brings one exact process to the front. Since macOS 14 a plain activate() from an app that
    /// isn't in front is ignored, so the active app (the launcher or menu you just clicked)
    /// hands focus over explicitly.
    public static func bringToFront(_ target: NSRunningApplication) {
        target.unhide()
        if #available(macOS 14.0, *) {
            NSApplication.shared.activate()
            NSApp.yieldActivation(to: target)
            if target.activate(from: NSRunningApplication.current, options: [.activateAllWindows]) { return }
        }
        target.activate(options: [.activateAllWindows])
    }
}
