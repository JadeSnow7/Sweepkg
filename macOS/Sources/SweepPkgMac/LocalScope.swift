import Darwin
import Foundation
import SweepPkgCore

/// The app passes one scope through launch, folder selection, refresh and every preview.
/// Tests supply a private workspace and their own receipt prefix. No path from a
/// snapshot, diagram, bundle preference or environment variable expands a live scan.
struct LocalScope: Sendable {
    var workspace = FileManager.default.homeDirectoryForCurrentUser.appending(path: "workspace", directoryHint: .isDirectory)
    var inventory = LocalPackageInventory.standard

    enum Failure: LocalizedError {
        case boundary, unavailable, denied, invalidDocument
        var errorDescription: String? {
            switch self {
            case .boundary: "请选择 ~/workspace 内的子目录。不能分析工作区根目录、外部路径或符号链接。"
            case .unavailable: "无法打开所选目录。它可能已移走，或文件类型已改变。"
            case .invalidDocument: "请选择不同的本地 JSON 文件，单个文件最多 16 MiB，不支持链接或空文件。"
            case .denied: "没有权限读取所选目录。已跳过该范围。"
            }
        }
    }

    func contains(_ url: URL) -> Bool {
        let path = url.path
        return url.isFileURL && path.hasPrefix(workspace.path + "/") &&
            !path.utf8.contains(0) && !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." })
    }

    func checkTarget(_ path: String, under folder: URL, isDirectory: Bool? = nil) throws {
        guard contains(URL(fileURLWithPath: path, isDirectory: false)),
              path == folder.path || path.hasPrefix(folder.path + "/"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { throw Failure.boundary }
        let fd = open(path, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        var info = stat()
        var root = stat()
        guard fstat(fd, &info) == 0, lstat(folder.path, &root) == 0, root.st_dev == info.st_dev,
              [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { throw Failure.boundary }
        if let isDirectory, isDirectory != (info.st_mode & S_IFMT == S_IFDIR) { throw Failure.unavailable }
    }

    func check(_ folder: URL) throws {
        let path = folder.path
        guard contains(folder) else { throw Failure.boundary }
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else {
            switch errno {
            case EACCES, EPERM: throw Failure.denied
            case ELOOP, EMLINK: throw Failure.boundary
            default: throw Failure.unavailable
            }
        }
        close(fd)
    }
}

struct ReadOptions: Sendable {
    var scope = LocalScope()
    var metadataOnly = true
    var includeSizes = false
    var depth = 5
    var children = 24
    var minimumPercent = 0.5
    var goalBytes: Int64 = 2_000_000
    var preserveDays: Int?

    var valid: Bool {
        depth >= 0 && children > 0 && (0...100).contains(minimumPercent) &&
        goalBytes > 0 && (preserveDays ?? 0) >= 0
    }
}
