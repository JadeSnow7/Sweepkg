import Darwin
import Foundation
import SweepPkgCore

enum ExampleError: LocalizedError {
    case changed, unavailable, notEligible, alreadyUsed

    var errorDescription: String? {
        switch self {
        case .changed: "示例内容或身份已变化。操作已停止，请重新载入示例。"
        case .unavailable: "无法创建独立示例。可以重新载入或选择要读取的文件夹。"
        case .notEligible: "当前选择不符合演示条件。请重新预览。"
        case .alreadyUsed: "本次示例已完成。重新载入示例后可以再次演示。"
        }
    }
}

/// Only files produced by the sample factory can own a record. No path in a report, saved
/// plan, selection or command-line argument is ever passed to the removal primitive.
private struct SampleItem: Sendable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t
    private let birthSeconds: Int
    private let birthNanos: Int
    private let changedSeconds: Int
    private let changedNanos: Int
    private let directory: Bool

    init(created url: URL, directory: Bool) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              info.st_uid == getuid(), directory || info.st_nlink == 1 else { throw ExampleError.changed }
        self.url = url
        self.directory = directory
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }

    private func matches(_ info: stat) -> Bool {
        guard info.st_dev == device, info.st_ino == inode, info.st_uid == getuid(),
              info.st_birthtimespec.tv_sec == birthSeconds, info.st_birthtimespec.tv_nsec == birthNanos
        else { return false }
        if directory { return info.st_mode & S_IFMT == S_IFDIR }
        return info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
            && info.st_ctimespec.tv_sec == changedSeconds && info.st_ctimespec.tv_nsec == changedNanos
    }

    func check(remove: Bool) throws {
        let parent = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard parent >= 0 else { throw ExampleError.changed }
        defer { close(parent) }
        var info = stat()
        let name = url.lastPathComponent
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0, matches(info) else {
            throw ExampleError.changed
        }
        if remove, unlinkat(parent, name, directory ? AT_REMOVEDIR : 0) != 0 { throw ExampleError.changed }
    }
}

/// A private, short-lived fixture. Cleanup visits exact names in reverse creation order,
/// skips replaced files and never recursively deletes a directory or follows a link.
final class SampleFiles: Sendable {
    private let items: [SampleItem]
    private let payload: SampleItem
    let base: URL
    var project: URL { base.appending(path: "Orchid") }
    var cache: URL { payload.url.deletingLastPathComponent() }
    var file: URL { payload.url }
    var protectedSource: URL { project.appending(path: "Sources/Orchid.swift") }

    init() throws {
        // Foundation may shorten /private/var back to /var. Match Core's canonical
        // spelling and open every ancestor without following symlinks, including /var.
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw ExampleError.unavailable
        }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appending(path: "SweepPkg-\(UUID().uuidString)", directoryHint: .isDirectory)
        var created: [SampleItem] = []
        do {
            func folder(_ url: URL) throws {
                guard mkdir(url.path, 0o700) == 0 else { throw ExampleError.unavailable }
                created.append(try SampleItem(created: url, directory: true))
            }
            func write(_ url: URL, data: Data, aged: Bool = false) throws {
                try data.write(to: url, options: .withoutOverwriting)
                if aged { try Self.age(url) }
                created.append(try SampleItem(created: url, directory: false))
            }
            try folder(root)
            let project = root.appending(path: "Orchid")
            try folder(project)
            for (path, text) in [("Package.swift", "// Synthetic package"), ("package.json", "{}"),
                                 ("pyproject.toml", "[project]\nname = 'orchid'")] {
                try write(project.appending(path: path), data: Data(text.utf8))
            }
            for (name, leaves, aged) in [
                (".build", [("Modules", 2_304), ("Objects", 1_536), ("Indexes", 896)], true),
                (".pytest_cache", [("test-index.bin", 3_072)], true),
                ("node_modules", [("vite", 1_408), ("typescript", 1_024)], false),
                ("Sources", [("Orchid.swift", 32), ("Editor.swift", 768), ("Preview.swift", 384)], false),
                ("Resources", [("Orchid.png", 1_280), ("Palette.png", 512)], false),
                (".venv", [("site-packages", 896)], false),
                ("dist", [("bundle.js", 512)], false)
            ] {
                let dir = project.appending(path: name)
                let directoryIndex = created.count
                try folder(dir)
                for (leaf, size) in leaves {
                    try write(dir.appending(path: leaf), data: Data(repeating: 42, count: size * 1_024), aged: aged)
                }
                if aged {
                    // APFS also moves the creation date when setting an earlier mtime.
                    try Self.age(dir)
                    created[directoryIndex] = try SampleItem(created: dir, directory: true)
                }
            }
            guard let target = created.first(where: { $0.url.lastPathComponent == "test-index.bin" })
            else { throw ExampleError.unavailable }
            payload = target
            try SamplePackages.populate(root: root, folder: folder, write: { try write($0, data: $1) })
            items = created
            base = root
        } catch {
            for item in created.reversed() { try? item.check(remove: true) }
            throw error
        }
    }

    private static func age(_ url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86_400)],
                                              ofItemAtPath: url.path)
    }

    func checkPayload() throws { try payload.check(remove: false) }

    func releaseGeneratedFiles() {
        for item in items.reversed() { try? item.check(remove: true) }
    }

    deinit { releaseGeneratedFiles() }
}

extension SampleFiles {
    /// All gates are checked again after capturing the baseline. A preview can describe
    /// several directories. This demonstration can remove exactly one generated file.
    func run(_ confirmation: ExampleConfirmation) async throws -> ExampleReceipt {
        let source = confirmation.workspace.source
        guard source.example === self, confirmation.workspace.eligible(for: confirmation.plan) else {
            throw ExampleError.notEligible
        }
        try checkPayload()
        let verifier = ReclaimVerifier(volumeCollector: source.volumes)
        let before = await verifier.checkpoint(paths: [file.path], protect: [protectedSource.path])
        guard before.targets.count == 1, let target = before.targets.first, target.exists,
              target.isComplete, target.fileCount == 1, target.footprintBytes > 0,
              before.protectedTargets.count == 1, let protected = before.protectedTargets.first,
              protected.isComplete, protected.exists, protected.fileCount == 1 else {
            throw ExampleError.changed
        }
        let current = try source.preview()
        guard current.report.change(since: confirmation.plan.report) == .unchanged,
              confirmation.workspace.eligible(for: current),
              try FileManager.default.contentsOfDirectory(atPath: cache.path) == [file.lastPathComponent] else {
            throw ExampleError.changed
        }
        try Task.checkCancellation()
        try payload.check(remove: true)
        return ExampleReceipt(before: before, source: source)
    }
}
