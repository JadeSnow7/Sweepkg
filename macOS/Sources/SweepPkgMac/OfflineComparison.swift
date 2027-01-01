import Darwin
import Foundation
import SweepPkgCore
import SweepPkgPresentation

extension LocalScope {
    /// Read only the explicitly selected, direct regular JSON file. Keep the
    /// descriptor throughout validation and do not revisit paths in its contents.
    func readDocument(_ url: URL) throws -> Data {
        guard url.pathExtension.lowercased() == "json", contains(url) else { throw Failure.boundary }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw errno == EACCES || errno == EPERM ? Failure.denied : Failure.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= 16 * 1024 * 1024,
              let data = try handle.read(upToCount: Int(info.st_size) + 1), info.st_size == data.count
        else { throw Failure.invalidDocument }
        return data
    }
}

enum ComparisonKind: String, CaseIterable, Sendable {
    case baseline = "本次与基线"
    case packages = "软件包快照"
    case role = "按角色比较"
    case verify = "空间复测"
}

enum OfflineComparison: Sendable {
    case packages(PackageComparison)
    case role(EnvironmentComparisonDocument)
    case verify(VerificationProjection)

    static func current(before: SnapshotDocument, after: SnapshotDocument) async throws -> Self {
        try Task.checkCancellation()
        let comparison = PackageComparison(before: before, after: after, beforeFile: "基线", afterFile: "当前")
        try Task.checkCancellation()
        return .packages(comparison)
    }

    static func files(_ urls: [URL], kind: ComparisonKind, role: String, scope: LocalScope) async throws -> Self {
        guard urls.count == 2 || (kind == .role && urls.count == 3),
              Set(urls.map(\.path)).count == urls.count, kind != .baseline else { throw LocalScope.Failure.invalidDocument }
        let names = urls.map(\.lastPathComponent)
        if kind == .verify {
            let checkpoints = try urls.map { url in
                try Task.checkCancellation()
                return try ReclaimCheckpointStore.decode(try scope.readDocument(url), source: url.lastPathComponent)
            }
            let verifier = ReclaimVerifier(volumeCollector: .localMetadata)
            return .verify(VerificationProjection(try await verifier.compare(before: checkpoints[0], after: checkpoints[1])))
        }
        let snapshots = try urls.map { url in
            try Task.checkCancellation()
            return try SnapshotStore.decode(try scope.readDocument(url), source: url.lastPathComponent)
        }
        try Task.checkCancellation()
        if kind == .role {
            return .role(try EnvironmentComparisonDocument(snapshots: snapshots, files: names, role: role))
        }
        return .packages(PackageComparison(before: snapshots[0], after: snapshots[1], beforeFile: names[0], afterFile: names[1]))
    }
}
