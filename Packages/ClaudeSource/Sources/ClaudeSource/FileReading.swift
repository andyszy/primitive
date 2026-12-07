import Darwin
import Foundation

/// Identity of a file version for caching: an unchanged (mtime, size) is never re-read.
struct FileStamp: Hashable, Sendable {
    var mtimeNanos: Int64
    var size: Int64

    init(_ st: stat) {
        mtimeNanos = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        size = Int64(st.st_size)
    }

    static func of(path: String) -> FileStamp? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return FileStamp(st)
    }
}

enum FileReading {
    /// Reads at most `limit` bytes from the start of the file, with the stamp taken from the
    /// same open file descriptor so the two always agree.
    static func readPrefix(path: String, limit: Int) -> (bytes: [UInt8], stamp: FileStamp)? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let want = min(limit, Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: want)
        var got = 0
        while got < want {
            let n = buffer.withUnsafeMutableBytes { raw in
                read(fd, raw.baseAddress! + got, want - got)
            }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            got += n
        }
        if got < want { buffer.removeLast(want - got) }
        return (buffer, FileStamp(st))
    }

    /// Reads the whole file (fallback and deep reads only).
    static func readAll(path: String) -> (data: Data, stamp: FileStamp)? {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        guard let data = try? handle.readToEnd() else { return nil }
        return (data, FileStamp(st))
    }

    /// Parses a whole JSON object and keeps only `keys`. The rest is dropped immediately.
    static func fullParse(data: Data, keys: Set<String>) -> [String: ScannedValue]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var out: [String: ScannedValue] = [:]
        for key in keys {
            if let v = obj[key] { out[key] = ScannedValue(foundation: v) }
        }
        return out
    }

    /// Entry names (no `.` or `..`), as native Swift strings. `readdir` is used instead of
    /// FileManager because bridged NSString names make hashing and prefix checks slow
    /// (~20 µs an entry across ~2,000 entries).
    static func listDirectory(_ path: String) -> [String] {
        guard let dir = opendir(path) else { return [] }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    static func isDirectory(_ path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }
}
