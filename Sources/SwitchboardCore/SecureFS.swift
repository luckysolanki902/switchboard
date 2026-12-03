import Darwin
import Foundation
import Security

/// File helpers that refuse symlinks, files owned by someone else, and group/world-writable
/// files, and that never leave a half-written or briefly world-readable config behind.
public enum SecureFS {
    /// Creates `url` (and missing parents) with mode 0700, or checks and tightens an existing one.
    public static func ensurePrivateDir(_ url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            guard errno == ENOENT else { throw posixError("Cannot inspect", url) }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard lstat(url.path, &st) == 0 else { throw posixError("Cannot create", url) }
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw SwitchboardError("\(url.path) must be a real folder, not a file or a link.")
        }
        guard st.st_uid == getuid() else { throw SwitchboardError("\(url.path) belongs to another user.") }
        if (st.st_mode & 0o077) != 0, chmod(url.path, 0o700) != 0 { throw posixError("Cannot restrict", url) }
    }

    /// Reads a private file. Returns nil when it does not exist.
    public static func readPrivateFile(_ url: URL, maxBytes: Int = 1 << 20) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw SwitchboardError("\(url.path) is a symbolic link; refusing to read it.") }
            throw posixError("Cannot open", url)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw posixError("Cannot inspect", url) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw SwitchboardError("\(url.path) is not a regular file.") }
        guard st.st_uid == getuid() else { throw SwitchboardError("\(url.path) belongs to another user.") }
        guard (st.st_mode & 0o022) == 0 else {
            throw SwitchboardError("\(url.path) is writable by other users. Fix it with: chmod 600 '\(url.path)'")
        }
        guard st.st_size <= off_t(maxBytes) else { throw SwitchboardError("\(url.path) is unexpectedly large.") }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n < 0 { if errno == EINTR { continue }; throw posixError("Cannot read", url) }
            if n == 0 { break }
            data.append(buffer, count: n)
            guard data.count <= maxBytes else { throw SwitchboardError("\(url.path) is unexpectedly large.") }
        }
        return data
    }

    /// Writes and syncs a private sibling file before publishing it. When replacing is false,
    /// an existing destination is left untouched, even if another process creates it first.
    public static func writePrivateFile(_ url: URL, _ data: Data, mode: mode_t = 0o600, replacing: Bool = true) throws {
        if !replacing {
            var st = stat()
            if lstat(url.path, &st) == 0 { return }
            guard errno == ENOENT else { throw posixError("Cannot inspect", url) }
        }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(randomHex(8)).tmp")
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { throw posixError("Cannot create", tmp) }
        defer { unlink(tmp.path) }
        do {
            defer { close(fd) }
            guard fchmod(fd, mode) == 0 else { throw posixError("Cannot set permissions on", tmp) }
            try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                guard let base = raw.baseAddress else { return }
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, base + offset, raw.count - offset)
                    if n < 0 { if errno == EINTR { continue }; throw posixError("Cannot write", tmp) }
                    offset += n
                }
            }
            guard fsync(fd) == 0 else { throw posixError("Cannot flush", tmp) }
        }
        if replacing {
            guard rename(tmp.path, url.path) == 0 else { throw posixError("Cannot replace", url) }
        } else {
            guard link(tmp.path, url.path) == 0 || errno == EEXIST else { throw posixError("Cannot create", url) }
        }
    }

    /// Runs `body` while holding an exclusive lock, so the CLI and the menu-bar app never
    /// interleave config writes.
    public static func withExclusiveLock<T>(_ lockURL: URL, _ body: () throws -> T) throws -> T {
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw posixError("Cannot open lock", lockURL) }
        defer { flock(fd, LOCK_UN); close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw posixError("Cannot lock", lockURL) }
        }
        return try body()
    }

    /// Takes a lock for the life of the process. Returns false if another process holds it.
    public static func holdLockForever(_ lockURL: URL) -> Bool {
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true }
        close(fd)
        return false
    }

    /// True if `url` exists as a real directory directly inside `parent` (no links involved).
    public static func isDirectChild(_ url: URL, of parent: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().path == parent.standardizedFileURL.path
            && url.lastPathComponent != ".." && url.lastPathComponent != "."
    }

    public static func randomHex(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        if SecRandomCopyBytes(kSecRandomDefault, bytes, &b) != errSecSuccess {
            for i in b.indices { b[i] = UInt8.random(in: 0...255) }
        }
        return b.map { String(format: "%02x", $0) }.joined()
    }

    static func posixError(_ what: String, _ url: URL) -> SwitchboardError {
        SwitchboardError("\(what) \(url.path): \(String(cString: strerror(errno)))")
    }
}
