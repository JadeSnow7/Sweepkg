import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct FileIdentity: Hashable, Sendable {
    let dev: UInt64
    let ino: UInt64

    init(_ info: stat) {
        dev = UInt64(truncatingIfNeeded: info.st_dev)
        ino = UInt64(truncatingIfNeeded: info.st_ino)
    }

    func measurementFingerprint(bytes: Int64) -> Int {
        var hasher = Hasher()
        hasher.combine(self)
        hasher.combine(bytes)
        return hasher.finalize()
    }
}

struct DiskFootprint: Sendable {
    var files = [FileIdentity: Int64]()
    var estimated = false
    var fileCount = 0
    var lastModified: Date?
    var physicalBytes: Int64 { files.values.reduce(0, +) }
    var identityFingerprint: Int { files.reduce(0) { $0 ^ $1.key.measurementFingerprint(bytes: $1.value) } }

    static func bytes(at path: String, excludingNames: Set<String> = []) -> Int64 {
        var footprint = Self()
        footprint.walk(path, excludingNames: excludingNames)
        return footprint.physicalBytes
    }

    mutating func add(_ info: stat) {
        let date = modificationDate(info)
        lastModified = max(lastModified ?? date, date)
        if files.updateValue(Int64(info.st_blocks) * 512, forKey: FileIdentity(info)) == nil,
           info.st_mode & S_IFMT != S_IFDIR { fileCount += 1 }
    }

    mutating func walk(_ root: String, excludingNames: Set<String> = [], allowedDevice: dev_t? = nil, onEntry: ((String, stat) -> Void)? = nil) {
        // POSIX follows a final symlink when its path has a trailing slash, even in lstat.
        var start = root[...]
        while start.count > 1 && start.last == "/" { start.removeLast() }
        var pending = [String(start)]
        while let path = pending.popLast() {
            if Task.isCancelled { estimated = true; return }
            guard let info = fileInfo(path), allowedDevice == nil || info.st_dev == allowedDevice else { estimated = true; continue }
            add(info)
            onEntry?(path, info)
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            do {
                for name in try directoryNames(at: path) where !excludingNames.contains(name) {
                    pending.append(path + "/" + name)
                }
            } catch {
                estimated = true
            }
        }
    }
}

struct AllocationMeasurement {
    let footprint: DiskFootprint
    let estimate: SharedSpaceEstimate

    static func scan(paths: [String], classifications: [String: SafetyGrade] = [:], allowedDevice: dev_t? = nil) -> Self {
        let roots = Set(paths.map(entryPath)).sorted()
        var footprint = DiskFootprint()
        var shared = SharedSpaceIndex()
        let selected = roots.filter { root in
            var ancestor = (root as NSString).deletingLastPathComponent
            while ancestor != root {
                if let grade = classifications[ancestor] { return grade != .safe }
                let next = (ancestor as NSString).deletingLastPathComponent
                if next == ancestor { break }
                ancestor = next
            }
            return true
        }
        var pending = selected.map { (root: $0, path: $0) }
        while let (root, path) = pending.popLast() {
            guard path == root || classifications[path].map({ $0 == .safe }) != false else { continue }
            if Task.isCancelled { footprint.estimated = true; break }
            guard let info = fileInfo(path), allowedDevice == nil || info.st_dev == allowedDevice else {
                footprint.estimated = true
                continue
            }
            footprint.add(info)
            shared.record(path: path, info: info)
            guard info.st_mode & S_IFMT == S_IFDIR else { continue }
            do {
                pending.append(contentsOf: try directoryNames(at: path).map { (root, path + "/" + $0) })
            } catch { footprint.estimated = true }
        }
        return .init(footprint: footprint, estimate: shared.estimate())
    }
}

// Foundation omits AppleDouble (._*) entries on macOS. Git audits and physical byte counts need them.
func directoryNames(at path: String) throws -> [String] {
    try readDirectoryNames(owning: open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC))
}

func directoryNames(descriptor: Int32) throws -> [String] {
    // fdopendir owns its descriptor; keep the caller's descriptor for openat traversal.
    try readDirectoryNames(owning: dup(descriptor))
}

func directoryNames(descriptor: Int32, remaining: inout Int) throws -> [String] {
    guard remaining > 0 else { throw CocoaError(.fileReadTooLarge) }
    return try readDirectoryNames(owning: dup(descriptor), remaining: &remaining)
}

private func readDirectoryNames(owning fd: Int32) throws -> [String] {
    var remaining = Int.max
    return try readDirectoryNames(owning: fd, remaining: &remaining)
}

private func readDirectoryNames(owning fd: Int32, remaining: inout Int) throws -> [String] {
    guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    guard let directory = fdopendir(fd) else {
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        close(fd)
        throw error
    }
    defer { closedir(directory) }
    var names = [String]()
    while true {
        errno = 0
        guard let entry = readdir(directory) else {
            if errno != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            return names
        }
        let name = entryName(entry)
        if name != ".", name != ".." {
            // Charge immediately. A later overflow or readdir error must not
            // restore entries already consumed in this directory.
            guard remaining > 0 else { throw CocoaError(.fileReadTooLarge) }
            remaining -= 1
            names.append(name)
        }
    }
}

private func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String {
    withUnsafePointer(to: &entry.pointee.d_name) {
        String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
    }
}

func fileInfo(_ path: String) -> stat? {
    var info = stat()
    guard !path.utf8.contains(0), lstat(path, &info) == 0 else { return nil }
    return info
}

func canonicalPath(_ path: String) -> String? {
    guard !path.utf8.contains(0), let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}

// Resolve parent aliases such as /var on macOS while preserving the final entry for lstat.
func entryPath(_ path: String) -> String {
    var entry = path[...]
    while entry.count > 1 {
        if entry.last == "/" { entry.removeLast() }
        else if entry.hasSuffix("/.") { entry.removeLast() }
        else { break }
    }
    let url = URL(fileURLWithPath: String(entry))
    if fileInfo(url.path).map({ $0.st_mode & S_IFMT }) != S_IFLNK {
        return canonicalPath(url.path) ?? url.path
    }
    let parent = url.deletingLastPathComponent().path
    guard let resolved = canonicalPath(parent) else { return url.path }
    return (resolved as NSString).appendingPathComponent(url.lastPathComponent)
}

func containsPath(_ root: String, _ path: String) -> Bool {
    path.utf8.elementsEqual(root.utf8) || path.utf8.starts(with: (root == "/" ? "/" : root + "/").utf8)
}

func modificationDate(_ info: stat) -> Date {
    #if os(Linux)
    let time = info.st_mtim
    #else
    let time = info.st_mtimespec
    #endif
    return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
}

func shellQuote(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
