import Foundation

/// Race-free file access for `FileToolPolicy`.
///
/// `authorize` validates a path, but re-opening that path by string afterwards lets a component be
/// swapped for a symlink between check and use. These helpers walk from the authorized root with
/// `openat(O_NOFOLLOW | O_DIRECTORY)` per component, so every hop is pinned to a directory fd and
/// a symlink substituted at any point makes the operation fail instead of escaping the root.
enum AnchoredFS {
    struct Failure: Error { let errno: Int32; let what: String }

    /// Opens the directory that contains `url`'s last component, without following links.
    static func openParent(of url: URL, root: URL) throws -> (fd: Int32, name: String) {
        let rootComps = root.standardizedFileURL.pathComponents.filter { $0 != "/" }
        let comps = url.standardizedFileURL.pathComponents.filter { $0 != "/" }
        guard comps.count > rootComps.count, Array(comps.prefix(rootComps.count)) == rootComps else {
            throw Failure(errno: EPERM, what: "outside root")
        }
        var fd = open(root.standardizedFileURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure(errno: errno, what: "open root") }
        for c in comps[rootComps.count..<(comps.count - 1)] {
            let next = openat(fd, c, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let e = errno
            close(fd)
            guard next >= 0 else { throw Failure(errno: e, what: c) }
            fd = next
        }
        return (fd, comps.last!)
    }

    static func read(_ url: URL, root: URL, limit: Int) throws -> (data: Data, size: Int, isDirectory: Bool) {
        let (dir, name) = try openParent(of: url, root: root)
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure(errno: errno, what: name) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw Failure(errno: errno, what: "stat") }
        if (st.st_mode & S_IFMT) == S_IFDIR { return (Data(), 0, true) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw Failure(errno: EINVAL, what: "not a regular file") }
        let size = Int(st.st_size)
        guard size <= limit else { return (Data(), size, false) }
        var out = Data(count: size)
        var got = 0
        while got < size {
            let n = out.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress! + got, size - got) }
            guard n > 0 else { if n < 0, errno == EINTR { continue }; break }
            got += n
        }
        return (out.prefix(got), size, false)
    }

    /// Writes atomically: temp file in the pinned parent, then `renameat`. With `overwrite == false`
    /// the final rename refuses an existing destination (`RENAME_EXCL`), closing the exists-check race.
    static func write(_ bytes: Data, to url: URL, root: URL, overwrite: Bool) throws -> Bool {
        let (dir, name) = try openParent(of: url, root: root)
        defer { close(dir) }
        var st = stat()
        let existed = fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0
        if existed {
            guard (st.st_mode & S_IFMT) == S_IFREG else { throw Failure(errno: (st.st_mode & S_IFMT) == S_IFLNK ? ELOOP : EISDIR, what: name) }
            guard overwrite else { throw Failure(errno: EEXIST, what: name) }
        }
        let tmp = ".thozha-\(UUID().uuidString).tmp"
        let fd = openat(dir, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw Failure(errno: errno, what: "temp") }
        var ok = true
        bytes.withUnsafeBytes { buf in
            var off = 0
            while off < buf.count {
                let n = Darwin.write(fd, buf.baseAddress! + off, buf.count - off)
                if n < 0 { if errno == EINTR { continue }; ok = false; return }
                off += n
            }
        }
        if ok { ok = fsync(fd) == 0 }
        close(fd)
        guard ok else { let e = errno; unlinkat(dir, tmp, 0); throw Failure(errno: e, what: "write") }
        let flags: UInt32 = overwrite ? 0 : UInt32(RENAME_EXCL)
        guard renameatx_np(dir, tmp, dir, name, flags) == 0 else {
            let e = errno; unlinkat(dir, tmp, 0); throw Failure(errno: e, what: name)
        }
        return existed
    }

    static func makeDirectory(_ url: URL, root: URL) throws -> Bool {
        let (dir, name) = try openParent(of: url, root: root)
        defer { close(dir) }
        if mkdirat(dir, name, 0o755) == 0 { return true }
        let e = errno
        var st = stat()
        if e == EEXIST, fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0, (st.st_mode & S_IFMT) == S_IFDIR { return false }
        throw Failure(errno: e, what: name)
    }
}

extension FileToolPolicy {
    /// The root that `authorize` matched for `url`.
    func anchorRoot(for url: URL) -> URL? {
        let p = url.standardizedFileURL.path
        return roots.map { $0.standardizedFileURL }
            .filter { p.hasPrefix($0.path + "/") }
            .max { $0.path.count < $1.path.count }
    }

    static func anchoredError(_ f: AnchoredFS.Failure, raw: String, path: String) -> FileToolError {
        switch f.errno {
        case ELOOP, EMLINK: return .symlink(path)
        case ENOENT: return .missing(raw)
        case ENOTDIR: return .notDirectory(path)
        case EEXIST: return .exists(raw)
        case EPERM: return .outsideScope(raw)
        default: return .io("\(f.what): \(String(cString: strerror(f.errno)))")
        }
    }
}
