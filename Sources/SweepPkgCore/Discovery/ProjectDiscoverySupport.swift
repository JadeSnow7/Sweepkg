import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

enum ProjectReadError: Error {
    case unreadable, changed
}

enum ProjectMarkers {
    static let entries: [(name: String, ecosystem: String)] = [
        ("Package.swift", "swift"), ("Cargo.toml", "rust"), ("package.json", "node"),
        ("pyproject.toml", "python"), ("requirements.txt", "python"),
    ]
    static let names = Set(entries.map(\.name))
    static let probes = names.union([".git"]).sorted()

    static func inspect(fd: Int32, directory: String) -> (markers: [String: stat], gaps: [ResourceReportGap]) {
        var markers: [String: stat] = [:]
        var gaps = [ResourceReportGap]()
        for name in probes {
            var info = stat()
            if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { markers[name] = info }
            else if errno != ENOENT {
                gaps.append(.init(code: "directory_entry_read_failed", subject: directory + "/" + name,
                                  reason: "The project marker could not be inspected."))
            }
        }
        return (markers, gaps)
    }
}

enum ProjectMarkerReader {
    static func readMarker(_ name: String, fd: Int32, maximum: Int = 1_048_576) throws -> Data {
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw ProjectReadError.unreadable }
        defer { close(file) }
        var before = stat()
        guard fstat(file, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              before.st_mode & 0o444 != 0, before.st_size <= maximum else { throw ProjectReadError.unreadable }
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = read(file, &buffer, buffer.count)
            guard count >= 0 else { throw ProjectReadError.unreadable }
            if count == 0 { break }
            guard result.count + count <= maximum else { throw ProjectReadError.unreadable }
            result.append(contentsOf: buffer.prefix(count))
        }
        var after = stat()
        var entry = stat()
        guard fstat(file, &after) == 0, fstatat(fd, name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              stable(before, after), stable(after, entry) else { throw ProjectReadError.changed }
        return result
    }

    static func stable(_ before: stat, _ after: stat) -> Bool {
        before.st_dev == after.st_dev && before.st_ino == after.st_ino && before.st_mode == after.st_mode
            && before.st_size == after.st_size && modificationDate(before) == modificationDate(after)
    }
}

// This detects lexical corruption only. It never claims to validate the full TOML grammar or dependency declarations.
enum TOMLLexicalCheck {
    static func isDefinitelyMalformed(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8) else { return true }
        let chars = Array(text.unicodeScalars)
        var index = 0
        var quote: Unicode.Scalar?
        var multiline = false
        var escaped = false
        var delimiters = [Unicode.Scalar]()
        var needsValue = false
        while index < chars.count {
            let char = chars[index]
            if let active = quote {
                if escaped { escaped = false; index += 1; continue }
                if active == "\"", char == "\\" { escaped = true; index += 1; continue }
                if !multiline, char == "\n" || char == "\r" { return true }
                if char == active {
                    if multiline {
                        var end = index
                        while end < chars.count, chars[end] == active { end += 1 }
                        if end - index >= 3 { quote = nil; multiline = false; index = end; continue }
                    } else { quote = nil }
                }
                index += 1
                continue
            }
            if char == "#" {
                while index < chars.count, chars[index] != "\n" { index += 1 }
                continue
            }
            if char == "\n" || char == "\r" {
                if needsValue { return true }
                index += 1
                continue
            }
            if char == " " || char == "\t" { index += 1; continue }
            if char.value < 0x20 || char.value == 0x7f { return true }
            if char == "=" { needsValue = true; index += 1; continue }
            needsValue = false
            if char == "\"" || char == "'" {
                quote = char
                multiline = index + 2 < chars.count && chars[index + 1] == char && chars[index + 2] == char
                index += multiline ? 3 : 1
                continue
            }
            if char == "[" || char == "{" { delimiters.append(char) }
            if char == "]" || char == "}" {
                let expected: Unicode.Scalar = char == "]" ? "[" : "{"
                guard delimiters.popLast() == expected else { return true }
            }
            index += 1
        }
        return quote != nil || !delimiters.isEmpty || needsValue
    }
}

struct ProjectGitMetadata {
    var repositoryRoot: String
    var worktreeRoot: String
    var sources: [String]

    static func read(directory: String, fd: Int32, scopeRoot: String, scopeFD: Int32) throws -> Self {
        let marker = directory + "/.git"
        var info = stat()
        guard fstatat(fd, ".git", &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw Failure(code: "git_metadata_read_failed") }
        if info.st_mode & S_IFMT == S_IFDIR {
            let git = openat(fd, ".git", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard git >= 0 else { throw Failure(code: "git_metadata_read_failed") }
            defer { close(git) }
            guard regular("HEAD", fd: git) else { throw Failure(code: "git_metadata_mismatch") }
            return .init(repositoryRoot: directory, worktreeRoot: directory, sources: [marker])
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Failure(code: "git_metadata_not_regular") }
        let pointer = try text(".git", fd: fd)
        guard pointer.hasPrefix("gitdir: "), !pointer.dropFirst(8).isEmpty else { throw Failure(code: "git_metadata_mismatch") }
        let adminPath = try scopedPath(String(pointer.dropFirst(8)), relativeTo: directory, root: scopeRoot)
        let admin = try openDirectory(adminPath, root: scopeRoot, rootFD: scopeFD)
        defer { close(admin) }
        let commonPath = try scopedPath(try text("commondir", fd: admin), relativeTo: adminPath, root: scopeRoot)
        guard URL(fileURLWithPath: commonPath).lastPathComponent == ".git",
              URL(fileURLWithPath: adminPath).deletingLastPathComponent().path == commonPath + "/worktrees" else {
            throw Failure(code: "git_metadata_mismatch")
        }
        let backlink = try scopedPath(try text("gitdir", fd: admin), relativeTo: adminPath, root: scopeRoot)
        guard backlink == marker else { throw Failure(code: "git_metadata_mismatch") }
        let common = try openDirectory(commonPath, root: scopeRoot, rootFD: scopeFD)
        defer { close(common) }
        guard regular("HEAD", fd: common) else { throw Failure(code: "git_metadata_mismatch") }
        let repository = URL(fileURLWithPath: commonPath).deletingLastPathComponent().path
        guard containsPath(scopeRoot, repository), try text(".git", fd: fd) == pointer else {
            throw Failure(code: "git_metadata_mismatch")
        }
        return .init(repositoryRoot: repository, worktreeRoot: directory,
                     sources: [marker, adminPath + "/commondir", adminPath + "/gitdir"])
    }

    struct Failure: Error { var code: String }

    private static func text(_ name: String, fd: Int32) throws -> String {
        do {
            let data = try ProjectMarkerReader.readMarker(name, fd: fd, maximum: 16_384)
            guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else {
                throw Failure(code: "git_metadata_mismatch")
            }
            let trimmed = text.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains("\r") else {
                throw Failure(code: "git_metadata_mismatch")
            }
            return trimmed
        } catch ProjectReadError.changed { throw Failure(code: "scan_changed") }
        catch let error as Failure { throw error }
        catch { throw Failure(code: "git_metadata_read_failed") }
    }

    private static func regular(_ name: String, fd: Int32) -> Bool {
        var info = stat()
        return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private static func scopedPath(_ value: String, relativeTo base: String, root: String) throws -> String {
        let absolute = value.hasPrefix("/") ? value : base + "/" + value
        var path = URL(fileURLWithPath: absolute).standardizedFileURL.path
        let alias = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        if alias != root, containsPath(alias, path) { path = root + String(path.dropFirst(alias.count)) }
        guard containsPath(root, path) else { throw Failure(code: "git_metadata_out_of_scope") }
        return path
    }

    private static func openDirectory(_ path: String, root: String, rootFD: Int32) throws -> Int32 {
        var fd = dup(rootFD)
        guard fd >= 0 else { throw Failure(code: "git_metadata_read_failed") }
        let suffix = path == root ? "" : String(path.dropFirst(root == "/" ? 1 : root.count + 1))
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0 else { close(fd); throw Failure(code: "git_metadata_read_failed") }
        for component in suffix.split(separator: "/") {
            let next = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw Failure(code: "git_metadata_read_failed") }
            fd = next
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == rootInfo.st_dev, info.st_mode & 0o444 != 0 else {
                close(fd)
                throw Failure(code: "git_metadata_out_of_scope")
            }
        }
        return fd
    }
}
