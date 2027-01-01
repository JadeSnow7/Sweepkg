import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

enum OrphanWorktreeComparator {
    // Compare path and link bytes exactly, including distinct Unicode normalizations.
    private enum Entry: Hashable {
        case directory
        case file(Int64, [UInt8])
        case symlink(Data)
    }
    private typealias Snapshot = [Data: Entry]

    static func compare(_ candidates: [WorktreeCandidate], warnings: inout Set<String>) -> [String: WorktreeDuplicateAnalysis] {
        var groups = [String: [String]]()
        for item in candidates where item.registration == nil {
            guard let repo = item.repo, item.path != repo,
                  fileInfo(item.path).map({ $0.st_mode & S_IFMT }) == S_IFDIR,
                  FileManager.default.isReadableFile(atPath: item.path) else { continue }
            groups[repo, default: []].append(item.path)
        }
        var results = [String: WorktreeDuplicateAnalysis]()
        for (repo, paths) in groups where paths.count >= 2 {
            var clusters = [Snapshot: [String]]()
            for path in paths.sorted() {
                do {
                    var entries = Snapshot()
                    try visit(path, in: AT_FDCWD, relative: "", entries: &entries)
                    clusters[entries, default: []].append(path)
                } catch {
                    warnings.insert("Cannot compare orphan worktree \(path): \(error.localizedDescription)")
                    results[path] = .init(groupId: repo, relation: .incomplete, comparedWithPath: nil,
                                          matchedFileCount: 0, matchedSymlinkCount: 0, differingEntryCount: 0,
                                          isComplete: false)
                }
            }
            guard let baseline = clusters.min(by: {
                $0.value.count == $1.value.count ? $0.value[0] < $1.value[0] : $0.value.count > $1.value.count
            }) else { continue }
            let canonical = baseline.value[0]
            for (entries, copies) in clusters {
                var files = 0, links = 0
                var differences = baseline.key.keys.count { entries[$0] == nil }
                for (path, entry) in entries {
                    guard baseline.key[path] == entry else {
                        differences += 1
                        continue
                    }
                    switch entry {
                    case .file: files += 1
                    case .symlink: links += 1
                    case .directory: break
                    }
                }
                for path in copies {
                    let original = path == canonical
                    results[path] = .init(groupId: repo,
                                          relation: original ? .canonical : (differences == 0 ? .identical : .divergent),
                                          comparedWithPath: original ? nil : canonical, matchedFileCount: files,
                                          matchedSymlinkCount: links, differingEntryCount: differences, isComplete: true)
                }
            }
        }
        return results
    }

    private static func visit(_ name: String, in parent: Int32, relative: String, entries: inout Snapshot) throws {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw LinkFileSystem.failure("stat", relative) }
        let type = info.st_mode & S_IFMT
        if name == ".DS_Store", type == S_IFREG { return }
        let key = Data(relative.utf8)
        if type == S_IFLNK {
            entries[key] = .symlink(Data(try LinkFileSystem.rawTarget(name, in: parent).utf8))
            return
        }
        guard type == S_IFDIR || type == S_IFREG, info.st_mode & 0o444 != 0 else {
            throw LinkError("Unsupported or unreadable entry: " + relative)
        }
        // Anchor each open to its parent and reject links substituted after the stat.
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | (type == S_IFDIR ? O_DIRECTORY : O_NONBLOCK))
        guard fd >= 0 else { throw LinkFileSystem.failure("open", relative) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, FileIdentity(opened) == FileIdentity(info) else {
            throw LinkError("Entry changed while opening: " + relative)
        }
        if type == S_IFDIR {
            entries[key] = .directory
            for child in try directoryNames(descriptor: fd).sorted() {
                if relative.isEmpty && child == ".git" { continue }
                try visit(child, in: fd, relative: relative.isEmpty ? child : relative + "/" + child, entries: &entries)
            }
        } else {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let digest = try SHA256Hasher.hash(file: handle)
            guard try handle.offset() == info.st_size else { throw LinkError("Short read: " + relative) }
            entries[key] = .file(Int64(info.st_size), digest)
        }
        guard fstat(fd, &opened) == 0, opened.st_size == info.st_size, modificationDate(opened) == modificationDate(info) else {
            throw LinkError("Entry changed during comparison: " + relative)
        }
    }
}

extension WorktreeDuplicateAnalysis {
    var reason: String {
        let counts = "\(matchedFileCount) files, \(matchedSymlinkCount) symlinks"
        switch relation {
        case .canonical: return "Comparison baseline (\(counts), excluding root .git and .DS_Store)"
        case .identical: return "Identical duplicate of \(comparedWithPath!) (\(counts), excluding root .git and .DS_Store)"
        case .divergent: return "Differs from \(comparedWithPath!) in \(differingEntryCount) entries (\(counts) matched)"
        case .incomplete: return "Duplicate comparison incomplete: could not inspect all entries"
        }
    }
}
