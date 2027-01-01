import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct CheckpointPathMeasurement: Codable, Sendable, Identifiable {
    public let path: String
    public var id: String { ResourceIdentity.path(path) }
    public let exists: Bool
    public let footprintBytes: Int64
    public let fileCount: Int
    public let isComplete: Bool
    public let volumeMountPoint: String?
}

extension CheckpointPathMeasurement {
    // Keep synthesized decoding of the original fields. A saved ID is never an input to selection.
    private enum OutputKeys: CodingKey {
        case resourceID, path, exists, footprintBytes, fileCount, isComplete, volumeMountPoint
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: OutputKeys.self)
        try fields.encode(id, forKey: .resourceID)
        try fields.encode(path, forKey: .path)
        try fields.encode(exists, forKey: .exists)
        try fields.encode(footprintBytes, forKey: .footprintBytes)
        try fields.encode(fileCount, forKey: .fileCount)
        try fields.encode(isComplete, forKey: .isComplete)
        try fields.encodeIfPresent(volumeMountPoint, forKey: .volumeMountPoint)
    }
}

public struct ProtectedFileEntry: Codable, Sendable, Equatable {
    public enum EntryType: String, Codable, Sendable { case file, symlink, directory }
    public let relativePath: String
    public let entryType: EntryType
    public let permissions: UInt16
    public let sizeBytes: Int64?
    public let sha256: String?
    public let symlinkTarget: String?
}

public struct ProtectedTargetSnapshot: Codable, Sendable {
    public let path: String
    public let exists: Bool
    public let isComplete: Bool
    public let fileCount: Int
    public let entries: [ProtectedFileEntry]
}

public struct GitBranchCommit: Codable, Sendable {
    public let name: String
    public let commit: String
}

public struct GitRepoBranchSnapshot: Codable, Sendable {
    public let path: String
    public let isComplete: Bool
    public let branches: [GitBranchCommit]
}

public struct BrokenSymlinkSample: Codable, Sendable, Equatable, Hashable {
    public let linkPath: String
    public let targetPath: String
}

public struct ProjectSymlinkBaseline: Codable, Sendable, Equatable {
    public let projectPath: String
    public let isComplete: Bool
    public let existingBrokenLinks: [BrokenSymlinkSample]
}

public struct AffectedProjectReport: Codable, Sendable, Equatable {
    public let projectPath: String
    public let brokenSymlinkCount: Int
    public let sampleBrokenLinks: [BrokenSymlinkSample]
    public let recoveryCommands: [String]
    public let reasons: [String]
    public let isComplete: Bool
}

public struct ReclaimCheckpointDocument: Codable, Sendable {
    public let schemaVersion: Int
    public let kind: String
    public let generatedAt: String
    public let tool: ToolInfo
    public let targets: [CheckpointPathMeasurement]
    public let totalFootprintBytes: Int64
    public let volumeDiagnostics: [VolumeDiagnostic]
    public let protectedTargets: [ProtectedTargetSnapshot]
    public let repositories: [GitRepoBranchSnapshot]
    public let projectBaselines: [ProjectSymlinkBaseline]?
    public let warnings: [String]
    public internal(set) var spaceAccounting: SelectedSpaceAccounting? = nil

    var protectedFileCount: Int { protectedTargets.reduce(0) { $0 + $1.fileCount } }
    var branchCount: Int { repositories.reduce(0) { $0 + $1.branches.count } }
}

public struct ReclaimCheckpointSavedDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim_checkpoint_saved"
    public let file: String
    public let generatedAt: String
    public let tool: ToolInfo
    public let targetCount: Int
    public let totalFootprintBytes: Int64
    public let protectedRootCount: Int
    public let protectedFileCount: Int
    public let repositoryCount: Int
    public let branchCount: Int
    public let checkedProjectCount: Int?
    public let volumeDiagnostics: [VolumeDiagnostic]
    public let warnings: [String]
    public let spaceAccounting: SelectedSpaceAccounting?

    public init(_ checkpoint: ReclaimCheckpointDocument, file: String) {
        self.file = file
        generatedAt = checkpoint.generatedAt
        tool = checkpoint.tool
        targetCount = checkpoint.targets.count
        totalFootprintBytes = checkpoint.totalFootprintBytes
        protectedRootCount = checkpoint.protectedTargets.count
        protectedFileCount = checkpoint.protectedFileCount
        repositoryCount = checkpoint.repositories.count
        branchCount = checkpoint.branchCount
        checkedProjectCount = checkpoint.projectBaselines?.count
        volumeDiagnostics = checkpoint.volumeDiagnostics
        warnings = checkpoint.warnings
        spaceAccounting = checkpoint.spaceAccounting
    }
}

public struct CheckpointPathDelta: Codable, Sendable, Identifiable {
    public let path: String
    public var id: String { ResourceIdentity.path(path) }
    public let existedBefore: Bool
    public let existsAfter: Bool
    public let footprintBeforeBytes: Int64
    public let footprintAfterBytes: Int64
    public let footprintDeltaBytes: Int64
    public let isComplete: Bool
}

extension CheckpointPathDelta {
    private enum OutputKeys: CodingKey {
        case resourceID, path, existedBefore, existsAfter, footprintBeforeBytes, footprintAfterBytes, footprintDeltaBytes, isComplete
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: OutputKeys.self)
        try fields.encode(id, forKey: .resourceID)
        try fields.encode(path, forKey: .path)
        try fields.encode(existedBefore, forKey: .existedBefore)
        try fields.encode(existsAfter, forKey: .existsAfter)
        try fields.encode(footprintBeforeBytes, forKey: .footprintBeforeBytes)
        try fields.encode(footprintAfterBytes, forKey: .footprintAfterBytes)
        try fields.encode(footprintDeltaBytes, forKey: .footprintDeltaBytes)
        try fields.encode(isComplete, forKey: .isComplete)
    }
}

public struct VolumeSamplePoint: Codable, Sendable {
    public let elapsedSeconds: Int
    public let timestamp: String
    public let availableBytes: Int64?
    public let availableDeltaFromBeforeBytes: Int64?
    public let usedBytes: Int64?
    public let vmVolumeUsedBytes: Int64?
    public let localSnapshotCount: Int?
}

public struct VolumeSpaceDelta: Codable, Sendable {
    public let mountPoint: String
    public let fileSystemType: String?
    public let availableBeforeBytes: Int64?
    public let availableAfterBytes: Int64?
    public let availableDeltaBytes: Int64?
    public let usedBeforeBytes: Int64?
    public let usedAfterBytes: Int64?
    public let usedDeltaBytes: Int64?
    public let vmUsedBeforeBytes: Int64?
    public let vmUsedAfterBytes: Int64?
    public let vmUsedDeltaBytes: Int64?
    public let snapshotsBeforeCount: Int?
    public let snapshotsAfterCount: Int?
    public let snapshotsBefore: [LocalSnapshotInfo]?
    public let snapshotsAfter: [LocalSnapshotInfo]?
    public let deletedOpenFilesBefore: Int?
    public let deletedOpenFilesAfter: Int?
    public let samplingPoints: [VolumeSamplePoint]?
    public internal(set) var availableDeltaMinusEstimateBytes: Int64? = nil
}

public struct GitBranchDelta: Codable, Sendable {
    public let repositoryPath: String
    public let name: String
    public let beforeCommit: String
    public let afterCommit: String?
}

public struct ReclaimIntegrityReport: Codable, Sendable {
    public let passed: Bool
    public let checkedProtectedRootCount: Int
    public let checkedProtectedFileCount: Int
    public let missingProtectedPaths: [String]
    public let modifiedProtectedPaths: [String]
    public let addedProtectedPaths: [String]
    public let checkedRepositoryCount: Int
    public let checkedBranchCount: Int
    public let missingBranches: [GitBranchDelta]
    public let changedBranches: [GitBranchDelta]
    public let warnings: [String]
}

public struct ReclaimVerificationDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim_verification"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let beforeFile: String
    public let afterFile: String?
    public let beforeAt: String
    public let afterAt: String
    public let footprintBeforeBytes: Int64
    public let footprintAfterBytes: Int64
    public let footprintDeltaBytes: Int64
    public let footprintReducedBytes: Int64
    public let targetDeltas: [CheckpointPathDelta]
    public let volumeDeltas: [VolumeSpaceDelta]
    public let reclaimConfidence: ReclaimConfidence
    public let recommendations: [String]
    public let integrity: ReclaimIntegrityReport
    public let affectedProjects: [AffectedProjectReport]?
    public let isComplete: Bool
    public let warnings: [String]
    public internal(set) var baselineSpaceAccounting: SelectedSpaceAccounting? = nil
}

private struct CheckpointError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

public enum ReclaimCheckpointStore {
    public static func save(_ document: ReclaimCheckpointDocument, to url: URL) throws {
        do { try writeJSONAtomically(document, to: url) }
        catch { throw CheckpointError("Cannot write checkpoint at \(url.path). Check the directory and permissions. \(error.localizedDescription)") }
    }

    public static func load(from url: URL) throws -> ReclaimCheckpointDocument {
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch { throw CheckpointError("Cannot read checkpoint at \(url.path). \(error.localizedDescription)") }
        return try decode(data, source: url.path)
    }

    public static func decode(_ data: Data, source: String) throws -> ReclaimCheckpointDocument {
        struct Header: Decodable {
            let schemaVersion: Int
            let kind: String
        }
        do {
            try StrictJSON.validateTokens(in: data)
            let decoder = JSONDecoder()
            let header = try decoder.decode(Header.self, from: data)
            guard header.schemaVersion == SweepPkgSchema.currentVersion else {
                throw CheckpointError("Unsupported checkpoint schema version \(header.schemaVersion) at \(source). Expected version \(SweepPkgSchema.currentVersion).")
            }
            guard header.kind == "reclaim_checkpoint" else {
                throw CheckpointError("Expected reclaim_checkpoint at \(source), found \(header.kind). Pass the file written by 'reclaim checkpoint'.")
            }
            let document = try decoder.decode(ReclaimCheckpointDocument.self, from: data)
            try validate(document)
            return document
        } catch let error as CheckpointError { throw error }
        catch {
            throw CheckpointError("Invalid checkpoint JSON at \(source). Use a file written by 'reclaim checkpoint'. \(error.localizedDescription)")
        }
    }

    fileprivate static func validate(_ document: ReclaimCheckpointDocument) throws {
        guard document.schemaVersion == SweepPkgSchema.currentVersion, document.kind == "reclaim_checkpoint" else {
            throw CheckpointError("Expected a current reclaim checkpoint.")
        }
        let projects = document.projectBaselines ?? []
        let groups = [document.targets.map(\.path), document.protectedTargets.map(\.path),
                      document.repositories.map(\.path), projects.map(\.projectPath)]
        guard groups.contains(where: { !$0.isEmpty }), groups.allSatisfy({ Set($0).count == $0.count }),
              groups.joined().allSatisfy({ $0.hasPrefix("/") && !$0.utf8.contains(0) }),
              document.totalFootprintBytes >= 0, document.targets.allSatisfy({ $0.footprintBytes >= 0 && $0.fileCount >= 0 }) else {
            throw CheckpointError("Invalid checkpoint scope. Expected unique absolute paths and nonnegative measurements.")
        }
        for project in projects {
            let links = project.existingBrokenLinks
            guard Set(links.map(\.linkPath)).count == links.count, links.allSatisfy({
                containsPath(project.projectPath, $0.linkPath) && !$0.linkPath.utf8.contains(0)
                    && $0.targetPath.hasPrefix("/") && !$0.targetPath.utf8.contains(0)
            }) else { throw CheckpointError("Invalid broken links for \(project.projectPath). Recreate the checkpoint.") }
        }
        let volumes = document.volumeDiagnostics
        let mounts = Set(volumes.map(\.mountPoint))
        guard mounts.count == volumes.count, Set(document.targets.compactMap(\.volumeMountPoint)).isSubset(of: mounts),
              volumes.allSatisfy({ [$0.availableBytes, $0.usedBytes, $0.vmVolumeUsedBytes].compactMap { $0 }.allSatisfy { $0 >= 0 } }) else {
            throw CheckpointError("Invalid checkpoint volume measurements.")
        }
        if let accounting = document.spaceAccounting {
            guard !document.targets.isEmpty, accounting.isValid(for: document.totalFootprintBytes) else {
                throw CheckpointError("Invalid checkpoint selection space accounting.")
            }
            if accounting.estimatedImmediateReclaimBytes != nil {
                let selectedMounts = Set(document.targets.compactMap(\.volumeMountPoint))
                guard document.targets.allSatisfy({ $0.exists && $0.isComplete && $0.volumeMountPoint != nil }),
                      volumes.filter({ selectedMounts.contains($0.mountPoint) }).allSatisfy({
                          $0.fileSystemType != nil && $0.deletedOpenFileCount == 0 && $0.localSnapshotStatus != .failed &&
                          ($0.fileSystemType != "apfs" || ($0.localSnapshotStatus == .supported && $0.localSnapshotCount == 0 && $0.snapshots?.isEmpty == true))
                      }) else { throw CheckpointError("Known checkpoint estimate conflicts with incomplete scope or volume diagnostics.") }
            }
        }
        for root in document.protectedTargets {
            guard Set(root.entries.map(\.relativePath)).count == root.entries.count,
                  root.fileCount == root.entries.count(where: { $0.entryType != .directory }),
                  !root.isComplete || !root.exists || root.entries.contains(where: { $0.relativePath == "." }),
                  root.entries.allSatisfy({ entry in
                      let path = entry.relativePath
                      guard path == "." || (!path.isEmpty && !path.utf8.contains(0)
                          && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })) else { return false }
                      return switch entry.entryType {
                      case .file: entry.sha256?.count == 64 && entry.sha256?.allSatisfy(\.isHexDigit) == true && entry.sizeBytes != nil
                      case .symlink: entry.symlinkTarget != nil
                      case .directory: true
                      }
                  }) else { throw CheckpointError("Invalid protected entries for \(root.path). Recreate the checkpoint.") }
        }
        for repo in document.repositories {
            guard Set(repo.branches.map(\.name)).count == repo.branches.count,
                  repo.branches.allSatisfy({ !$0.name.isEmpty && [40, 64].contains($0.commit.count) && $0.commit.allSatisfy(\.isHexDigit) }) else {
                throw CheckpointError("Invalid or duplicate branch in checkpoint for \(repo.path).")
            }
        }
    }
}

private struct ProtectedScan {
    var entries = [ProtectedFileEntry]()
    var warnings = [String]()

    mutating func snapshot(_ path: String) -> ProtectedTargetSnapshot {
        let exists = fileInfo(path) != nil
        if exists {
            visit(path, in: AT_FDCWD, relative: ".", root: path)
        } else {
            warnings.append("Missing or inaccessible protected path: \(path)")
        }
        return .init(path: path, exists: exists, isComplete: warnings.isEmpty,
                     fileCount: entries.count { $0.entryType != .directory },
                     entries: entries.sorted { $0.relativePath < $1.relativePath })
    }

    // Open each child relative to the inspected parent. Never traverse a replacement link.
    private mutating func visit(_ name: String, in parent: Int32, relative: String, root: String) {
        do {
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw LinkFileSystem.failure("fstatat", name)
            }
            let permissions = UInt16(info.st_mode & 0o7777)
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK {
                let target = try LinkFileSystem.rawTarget(name, in: parent)
                entries.append(.init(relativePath: relative, entryType: .symlink, permissions: permissions,
                                     sizeBytes: nil, sha256: nil, symlinkTarget: target))
                return
            }
            guard type == S_IFDIR || type == S_IFREG else { throw CheckpointError("Unsupported file type") }
            let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | (type == S_IFDIR ? O_DIRECTORY : O_NONBLOCK)
            let fd = openat(parent, name, flags)
            guard fd >= 0 else { throw LinkFileSystem.failure("openat", name) }
            defer { close(fd) }
            var opened = stat()
            guard fstat(fd, &opened) == 0, FileIdentity(opened) == FileIdentity(info) else {
                throw CheckpointError("Entry changed while opening")
            }
            if type == S_IFDIR {
                entries.append(.init(relativePath: relative, entryType: .directory, permissions: permissions,
                                     sizeBytes: nil, sha256: nil, symlinkTarget: nil))
                for child in try directoryNames(descriptor: fd) {
                    visit(child, in: fd, relative: relative == "." ? child : relative + "/" + child, root: root)
                }
            } else {
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                let digest = try SHA256Hasher.hash(file: handle).map { String(format: "%02x", $0) }.joined()
                guard try handle.offset() == info.st_size, fstat(fd, &opened) == 0,
                      opened.st_size == info.st_size, modificationDate(opened) == modificationDate(info) else {
                    throw CheckpointError("File changed during scan")
                }
                entries.append(.init(relativePath: relative, entryType: .file, permissions: permissions,
                                     sizeBytes: Int64(info.st_size), sha256: digest, symlinkTarget: nil))
            }
        } catch {
            warnings.append("Cannot inspect \(root) (\(relative)): \(error.localizedDescription)")
        }
    }
}

private struct ProjectScan {
    private enum Scope { case project, modules, entries }
    private var links = [BrokenSymlinkSample]()
    private var rootFiles = Set<String>()
    private(set) var warnings = [String]()

    mutating func snapshot(_ root: String) -> ProjectSymlinkBaseline {
        visit(root, in: AT_FDCWD, path: root, scope: .project)
        return .init(projectPath: root, isComplete: warnings.isEmpty,
                     existingBrokenLinks: links.sorted { $0.linkPath < $1.linkPath })
    }

    private mutating func visit(_ name: String, in parent: Int32, path: String, scope: Scope) {
        do {
            let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw LinkFileSystem.failure("openat", name) }
            defer { close(fd) }
            for child in try directoryNames(descriptor: fd) where child != ".git" {
                let entry = (path as NSString).appendingPathComponent(child)
                do {
                    var info = stat()
                    guard fstatat(fd, child, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                        throw LinkFileSystem.failure("fstatat", child)
                    }
                    switch info.st_mode & S_IFMT {
                    case S_IFLNK:
                        if fstatat(fd, child, &info, 0) != 0 {
                            guard errno == ENOENT else { throw LinkFileSystem.failure("stat", child) }
                            let raw = try LinkFileSystem.rawTarget(child, in: fd)
                            let target = raw.hasPrefix("/") ? raw : (path as NSString).appendingPathComponent(raw)
                            links.append(.init(linkPath: entry, targetPath: normalizedProjectPath(target)))
                        }
                    case S_IFDIR:
                        // Workspace packages expose links here, but installed package contents are out of scope.
                        switch scope {
                        case .project:
                            if [".build", "target", ".venv", "venv", "DerivedData"].contains(child) { continue }
                            visit(child, in: fd, path: entry, scope: child == "node_modules" ? .modules : .project)
                        case .modules where child == ".bin" || child.hasPrefix("@"):
                            visit(child, in: fd, path: entry, scope: .entries)
                        default: break
                        }
                    case S_IFREG where parent == AT_FDCWD: rootFiles.insert(child)
                    default: break
                    }
                } catch {
                    warnings.append("Cannot inspect \(entry): \(error.localizedDescription)")
                }
            }
        } catch {
            warnings.append("Cannot scan project directory \(path): \(error.localizedDescription)")
        }
    }

    var recoveryCommands: [String] {
        var commands = [String]()
        if rootFiles.contains("pnpm-lock.yaml") { commands.append("pnpm install") }
        if rootFiles.contains("package-lock.json") { commands.append("npm ci") }
        if rootFiles.contains("yarn.lock") { commands.append("yarn install") }
        if !rootFiles.isDisjoint(with: ["bun.lock", "bun.lockb"]) { commands.append("bun install") }
        if commands.isEmpty && rootFiles.contains("package.json") { commands.append("npm install") }
        if rootFiles.contains("Cargo.toml") { commands.append("cargo build") }
        if rootFiles.contains("Package.swift") { commands.append("swift package resolve") }
        if rootFiles.contains("uv.lock") { commands.append("uv sync") }
        else if rootFiles.contains("requirements.txt") { commands.append("python3 -m pip install -r requirements.txt") }
        else if rootFiles.contains("pyproject.toml") { commands.append("Reinstall Python project dependencies") }
        return commands
    }
}

// A deleted target may have several missing components below an alias such as /var.
private func normalizedProjectPath(_ path: String) -> String {
    let url = URL(fileURLWithPath: path, isDirectory: false).absoluteURL.standardized
    var parent = url.deletingLastPathComponent()
    var suffix = [url.lastPathComponent]
    while parent.path != "/", canonicalPath(parent.path) == nil {
        suffix.append(parent.lastPathComponent)
        parent.deleteLastPathComponent()
    }
    return suffix.reversed().reduce(canonicalPath(parent.path) ?? parent.path) {
        ($0 as NSString).appendingPathComponent($1)
    }
}

private func inferredProjects(for paths: [String]) -> [String] {
    let artifacts: Set<String> = ["node_modules", ".build", "target", "build", "dist", ".next",
                                  ".nuxt", ".vite", ".venv", "venv", "out", "DerivedData"]
    let manifests = ["Cargo.toml", "Package.swift", "pyproject.toml", "requirements.txt",
                     "uv.lock", "pnpm-lock.yaml", "package-lock.json", "yarn.lock", "bun.lock", "bun.lockb"]
    var projects = Set<String>()
    for path in paths where artifacts.contains((path as NSString).lastPathComponent) {
        var parent = (path as NSString).deletingLastPathComponent
        var project: String?
        while parent != "/" {
            func has(_ name: String) -> Bool { fileInfo(parent + "/" + name).map { $0.st_mode & S_IFMT } == S_IFREG }
            if has("pnpm-workspace.yaml") { project = parent; break }
            if has("package.json") || (project == nil && manifests.contains(where: has)) { project = parent }
            parent = (parent as NSString).deletingLastPathComponent
        }
        if let project { projects.insert(project) }
    }
    var outermost = [String]()
    for path in projects.sorted() where !outermost.contains(where: { containsPath($0, path) }) {
        outermost.append(path)
    }
    return outermost
}

private func projectReports(before: [ProjectSymlinkBaseline], offline: [ProjectSymlinkBaseline]?,
                            requested: [String], changes: [CheckpointPathDelta],
                            incomplete: inout Bool, warnings: inout [String]) -> [AffectedProjectReport] {
    let previous = Dictionary(uniqueKeysWithValues: before.map { ($0.projectPath, $0) })
    let recorded = Dictionary(uniqueKeysWithValues: (offline ?? []).map { ($0.projectPath, $0) })
    var cleaned = changes.filter { $0.footprintDeltaBytes < 0 }.map(\.path)
    var roots = Set(previous.keys).union(recorded.keys)
    if offline == nil {
        roots.formUnion(requested.map(entryPath))
        cleaned = cleaned.map(normalizedProjectPath)
    }
    let inferred = offline == nil && roots.isEmpty
    let paths = inferred ? inferredProjects(for: cleaned) : roots.sorted()
    var reports = [AffectedProjectReport]()
    for path in paths {
        var scan = ProjectScan()
        let current: ProjectSymlinkBaseline?
        if offline == nil {
            current = scan.snapshot(path)
            warnings += scan.warnings
        } else {
            current = recorded[path]
        }
        let baseline = previous[path]
        let complete = current?.isComplete == true && baseline?.isComplete != false
        if !complete {
            incomplete = true
            warnings.append("Incomplete project symlink comparison: \(path)")
        }
        let old = Set(baseline?.existingBrokenLinks ?? [])
        let broken = (current?.existingBrokenLinks ?? []).filter { link in
            if baseline != nil { return !old.contains(link) }
            return cleaned.contains { containsPath($0, link.targetPath) }
        }
        guard !broken.isEmpty || (!inferred && !complete) else { continue }
        var reasons = [String]()
        if !broken.isEmpty {
            reasons.append(baseline == nil ? "Broken symlinks point into targets with reduced footprint."
                           : "Broken symlinks were absent from the baseline.")
        }
        if !complete { reasons.append("The project symlink comparison is incomplete.") }
        if offline != nil { reasons.append("Offline checkpoints do not record project manifests.") }
        reports.append(.init(projectPath: path, brokenSymlinkCount: broken.count,
                             sampleBrokenLinks: Array(broken.sorted { $0.linkPath < $1.linkPath }.prefix(20)),
                             recoveryCommands: scan.recoveryCommands, reasons: reasons, isComplete: complete))
    }
    return reports
}

public struct ReclaimVerifier: Sendable {
    private let volumeCollector: VolumeDiagnosticsCollector
    private let runner: any CommandRunning
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Int) async throws -> Void

    public init(volumeCollector: VolumeDiagnosticsCollector = .system, runner: any CommandRunning = ProcessRunner(),
                now: @escaping @Sendable () -> Date = { Date() },
                sleep: @escaping @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.volumeCollector = volumeCollector
        self.runner = runner
        self.now = now
        self.sleep = sleep
    }

    public func checkpoint(paths: [String] = [], protect: [String] = [], repos: [String] = [],
                           checkProjects: [String] = []) async -> ReclaimCheckpointDocument {
        await capture(paths: paths, protect: protect, repos: repos, checkProjects: checkProjects, collectAllocation: true)
    }

    private func capture(paths: [String], protect: [String], repos: [String], checkProjects: [String],
                         collectAllocation: Bool) async -> ReclaimCheckpointDocument {
        let roots = ReclaimSelectionMeasurement.roots
        var warnings = [String]()
        let protected = roots(protect).map { path in
            var scan = ProtectedScan()
            let result = scan.snapshot(path)
            warnings += scan.warnings
            return result
        }
        var repositories = [GitRepoBranchSnapshot]()
        for path in roots(repos) {
            let branches = await branches(in: path)
            if branches == nil { warnings.append("Cannot read all local Git branches in \(path)") }
            repositories.append(.init(path: path, isComplete: branches != nil, branches: branches ?? []))
        }
        let projects = Set(checkProjects.map(entryPath)).sorted().map { path in
            var scan = ProjectScan()
            let result = scan.snapshot(path)
            warnings += scan.warnings
            return result
        }
        let selection = ReclaimSelectionMeasurement.measure(paths: paths, volumeCollector: volumeCollector,
                                                             collectAllocation: collectAllocation, missingIsIncomplete: false)
        warnings += selection.warnings
        return .init(schemaVersion: SweepPkgSchema.currentVersion, kind: "reclaim_checkpoint",
                     generatedAt: SweepPkgJSON.timestamp(now()), tool: ToolInfo(), targets: selection.targets,
                     totalFootprintBytes: selection.totalFootprintBytes, volumeDiagnostics: selection.volumeDiagnostics,
                     protectedTargets: protected, repositories: repositories,
                     projectBaselines: projects.isEmpty ? nil : projects, warnings: warnings,
                     spaceAccounting: selection.spaceAccounting)
    }

    private func branches(in path: String) async -> [GitBranchCommit]? {
        guard let git = ToolLocator.find("git")?.path else { return nil }
        let result = await runner.run(executable: git,
                                      arguments: ["-C", path, "for-each-ref", "--format=%(refname:short)%00%(objectname)", "refs/heads"],
                                      environment: ["GIT_OPTIONAL_LOCKS": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0"])
        guard result.reason == .exit, result.exitCode == 0, !result.outputMayBeIncomplete,
              !result.stdoutTruncated, !result.stderrTruncated, result.stderr.isEmpty,
              let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        var branches = [GitBranchCommit]()
        var names = Set<String>()
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false)
            guard fields.count == 2, !fields[0].isEmpty, names.insert(String(fields[0])).inserted,
                  [40, 64].contains(fields[1].count), fields[1].allSatisfy(\.isHexDigit) else { return nil }
            branches.append(.init(name: String(fields[0]), commit: String(fields[1])))
        }
        return branches.sorted { $0.name < $1.name }
    }

    public func verify(beforeFile: String, afterFile: String? = nil, wait: [Int] = [],
                       checkProjects: [String] = []) async throws -> ReclaimVerificationDocument {
        guard afterFile == nil || checkProjects.isEmpty else {
            throw CheckpointError("Use --check-project with live verification only.")
        }
        guard wait.isEmpty || (afterFile == nil && wait.allSatisfy({ $0 >= 0 })) else {
            throw CheckpointError("Use nonnegative wait intervals with live verification only.")
        }
        let before = try ReclaimCheckpointStore.load(from: URL(fileURLWithPath: beforeFile))
        let after: ReclaimCheckpointDocument
        if let afterFile {
            after = try ReclaimCheckpointStore.load(from: URL(fileURLWithPath: afterFile))
        } else {
            after = await capture(paths: before.targets.map(\.path), protect: before.protectedTargets.map(\.path),
                                  repos: before.repositories.map(\.path), checkProjects: [], collectAllocation: false)
        }
        return try await compareEvidence(before, after, beforeFile: beforeFile, afterFile: afterFile,
                                         wait: wait, checkProjects: checkProjects)
    }

    /// Keep interactive checkpoints in memory. Both inputs are untrusted observations, even
    /// when created by the same process. Comparing them must never revisit their saved paths.
    func compareEvidence(_ before: ReclaimCheckpointDocument, _ after: ReclaimCheckpointDocument) async throws -> ReclaimVerificationDocument {
        try ReclaimCheckpointStore.validate(before)
        try ReclaimCheckpointStore.validate(after)
        return try await compareEvidence(before, after, beforeFile: "memory://before", afterFile: "memory://after",
                                         wait: [], checkProjects: [])
    }

    private func compareEvidence(_ before: ReclaimCheckpointDocument, _ after: ReclaimCheckpointDocument,
                                 beforeFile: String, afterFile: String?, wait: [Int],
                                 checkProjects: [String]) async throws -> ReclaimVerificationDocument {
        let targets = Dictionary(uniqueKeysWithValues: after.targets.map { ($0.path, $0) })
        guard Set(before.targets.map(\.path)) == Set(targets.keys) else {
            throw CheckpointError("Checkpoint targets differ. Use the same --path arguments, including removed paths.")
        }
        let changes = before.targets.map { old in
            let new = targets[old.path]!
            return CheckpointPathDelta(path: old.path, existedBefore: old.exists, existsAfter: new.exists,
                                       footprintBeforeBytes: old.footprintBytes, footprintAfterBytes: new.footprintBytes,
                                       footprintDeltaBytes: new.footprintBytes - old.footprintBytes,
                                       isComplete: old.isComplete && new.isComplete)
        }
        let delta = after.totalFootprintBytes - before.totalFootprintBytes
        let reduced = max(0, -delta)
        var warnings = before.warnings + after.warnings
        var incomplete = changes.contains { !$0.isComplete }
        for old in before.targets where old.volumeMountPoint == nil || old.volumeMountPoint != targets[old.path]?.volumeMountPoint {
            incomplete = true
            warnings.append("Cannot compare the same volume for \(old.path)")
        }

        var samples = [(elapsed: Int, timestamp: String, volumes: [VolumeDiagnostic])]()
        if !wait.isEmpty {
            samples.append((0, after.generatedAt, after.volumeDiagnostics))
            var elapsed = 0
            for seconds in wait {
                try await sleep(seconds)
                elapsed += seconds
                let volumes = volumeCollector.collect(paths: after.targets.map { ReclaimSelectionMeasurement.volumePath($0.path) })
                samples.append((elapsed, SweepPkgJSON.timestamp(now()), volumes))
                warnings += volumes.flatMap(\.warnings)
            }
        }
        let diagnostics = before.volumeDiagnostics + after.volumeDiagnostics + samples.dropFirst().flatMap(\.volumes)
        let failedSnapshots = diagnostics.contains { $0.localSnapshotStatus == .failed }
        if failedSnapshots || diagnostics.contains(where: { $0.availableBytes == nil || $0.usedBytes == nil || $0.deletedOpenFileCount == nil }) {
            incomplete = true
        }
        let mounts = Set((before.volumeDiagnostics + after.volumeDiagnostics).map(\.mountPoint)).sorted()
        var volumes = mounts.map { mount in
            let old = before.volumeDiagnostics.first { $0.mountPoint == mount }
            let new = after.volumeDiagnostics.first { $0.mountPoint == mount }
            let points = samples.map { sample in
                let volume = sample.volumes.first { $0.mountPoint == mount }
                if volume == nil {
                    incomplete = true
                    warnings.append("Missing volume sample at \(sample.elapsed)s: \(mount)")
                }
                return VolumeSamplePoint(elapsedSeconds: sample.elapsed, timestamp: sample.timestamp,
                                         availableBytes: volume?.availableBytes,
                                         availableDeltaFromBeforeBytes: difference(old?.availableBytes, volume?.availableBytes),
                                         usedBytes: volume?.usedBytes, vmVolumeUsedBytes: volume?.vmVolumeUsedBytes,
                                         localSnapshotCount: volume?.localSnapshotCount)
            }
            if old == nil || new == nil { incomplete = true }
            return VolumeSpaceDelta(mountPoint: mount, fileSystemType: new?.fileSystemType ?? old?.fileSystemType,
                                    availableBeforeBytes: old?.availableBytes, availableAfterBytes: new?.availableBytes,
                                    availableDeltaBytes: difference(old?.availableBytes, new?.availableBytes),
                                    usedBeforeBytes: old?.usedBytes, usedAfterBytes: new?.usedBytes,
                                    usedDeltaBytes: difference(old?.usedBytes, new?.usedBytes),
                                    vmUsedBeforeBytes: old?.vmVolumeUsedBytes, vmUsedAfterBytes: new?.vmVolumeUsedBytes,
                                    vmUsedDeltaBytes: difference(old?.vmVolumeUsedBytes, new?.vmVolumeUsedBytes),
                                    snapshotsBeforeCount: old?.localSnapshotCount, snapshotsAfterCount: new?.localSnapshotCount,
                                    snapshotsBefore: old?.snapshots, snapshotsAfter: new?.snapshots,
                                    deletedOpenFilesBefore: old?.deletedOpenFileCount, deletedOpenFilesAfter: new?.deletedOpenFileCount,
                                    samplingPoints: points.isEmpty ? nil : points)
        }
        let projects = projectReports(before: before.projectBaselines ?? [],
                                      offline: afterFile == nil ? nil : (after.projectBaselines ?? []),
                                      requested: checkProjects, changes: changes,
                                      incomplete: &incomplete, warnings: &warnings)
        let integrity = ReclaimIntegrityReport.compare(before, after)
        let baselineEstimate = before.spaceAccounting?.estimatedImmediateReclaimBytes
        let canCompareEstimate = !incomplete && !before.targets.isEmpty && volumes.count == 1 &&
            before.targets.allSatisfy({ $0.exists && $0.isComplete && $0.volumeMountPoint == volumes[0].mountPoint }) &&
            after.targets.allSatisfy({ !$0.exists && $0.isComplete && $0.volumeMountPoint == volumes[0].mountPoint })
        if canCompareEstimate, let baselineEstimate, let gain = volumes[0].availableDeltaBytes {
            let difference = gain.subtractingReportingOverflow(baselineEstimate)
            if difference.overflow {
                incomplete = true
                warnings.append("Volume available delta minus estimate exceeds the supported integer range")
            } else { volumes[0].availableDeltaMinusEstimateBytes = difference.partialValue }
        }
        var recommendations = [String]()
        var confidence: ReclaimConfidence = incomplete || reduced == 0 || volumes.isEmpty ? .unknown : .high
        if incomplete { recommendations.append("Repeat incomplete scans before relying on the measured change.") }
        if !projects.isEmpty {
            recommendations.append("Review affected projects and reinstall or rebuild dependencies before the next run.")
        }
        if failedSnapshots { recommendations.append("Check local snapshot status again before expanding cleanup.") }
        if (after.volumeDiagnostics + samples.dropFirst().flatMap(\.volumes)).contains(where: { ($0.deletedOpenFileCount ?? 0) > 0 }) {
            confidence = .low
            recommendations.append("Check processes holding deleted files open and remeasure after they release them.")
        }
        for volume in volumes where reduced > 0 {
            // A different volume's gain cannot compensate for a shortfall on this one.
            let footprintExpected = volumes.count == 1 ? reduced : zip(before.targets, changes)
                .filter { $0.0.volumeMountPoint == volume.mountPoint }
                .map { -$0.1.footprintDeltaBytes }.max() ?? 0
            let expected = canCompareEstimate ? (baselineEstimate ?? footprintExpected) : footprintExpected
            guard expected > 0, let gain = volume.availableDeltaBytes else { continue }
            if gain <= 0 || Double(gain) < Double(expected) * 0.5 {
                if !failedSnapshots || (volume.snapshotsAfterCount ?? 0) > 0 { confidence = .low }
                if (volume.snapshotsAfterCount ?? 0) > 0 {
                    recommendations.append("Check local snapshots on \(volume.mountPoint) and pause expanding cleanup. Available space grew much less than the footprint reduction or did not increase.")
                } else {
                    recommendations.append("Check concurrent writes and shared blocks on \(volume.mountPoint). Remeasure available space before expanding cleanup.")
                }
            } else if confidence == .high && (volume.snapshotsAfterCount ?? 0) > 0 {
                confidence = .medium
            }
        }
        return .init(generatedAt: SweepPkgJSON.timestamp(now()), beforeFile: beforeFile, afterFile: afterFile, beforeAt: before.generatedAt, afterAt: after.generatedAt,
                     footprintBeforeBytes: before.totalFootprintBytes, footprintAfterBytes: after.totalFootprintBytes,
                     footprintDeltaBytes: delta, footprintReducedBytes: reduced, targetDeltas: changes, volumeDeltas: volumes,
                     reclaimConfidence: confidence, recommendations: recommendations, integrity: integrity,
                     affectedProjects: projects.isEmpty ? nil : projects,
                     isComplete: !incomplete && integrity.warnings.isEmpty, warnings: Set(warnings).sorted(),
                     baselineSpaceAccounting: before.spaceAccounting)
    }
}

private func difference(_ before: Int64?, _ after: Int64?) -> Int64? {
    guard let before, let after else { return nil }
    return after - before
}

private extension ReclaimIntegrityReport {
    static func compare(_ before: ReclaimCheckpointDocument, _ after: ReclaimCheckpointDocument) -> Self {
        var missing = Set<String>(), modified = Set<String>()
        var missingBranches = [GitBranchDelta](), changedBranches = [GitBranchDelta]()
        var warnings = [String]()
        func entries(_ roots: [ProtectedTargetSnapshot]) -> [String: ProtectedFileEntry] {
            var result = [String: ProtectedFileEntry]()
            for root in roots {
                if !root.isComplete || !root.exists { warnings.append("Incomplete protected scan: \(root.path)") }
                if !root.exists { missing.insert(root.path) }
                for entry in root.entries {
                    let path = entry.relativePath == "." ? root.path : (root.path as NSString).appendingPathComponent(entry.relativePath)
                    result[path] = entry
                }
            }
            return result
        }
        let oldFiles = entries(before.protectedTargets)
        let newFiles = entries(after.protectedTargets)
        let afterRoots = Set(after.protectedTargets.map(\.path))
        for root in before.protectedTargets where !afterRoots.contains(root.path) {
            warnings.append("Protected root not checked: \(root.path)")
        }
        for (path, old) in oldFiles {
            guard let new = newFiles[path] else { missing.insert(path); continue }
            if old != new { modified.insert(path) }
        }
        let added = Set(newFiles.keys).subtracting(oldFiles.keys)

        for repo in before.repositories + after.repositories where !repo.isComplete {
            warnings.append("Incomplete branch scan: \(repo.path)")
        }
        for repo in before.repositories {
            guard let new = after.repositories.first(where: { $0.path == repo.path }) else {
                warnings.append("Repository not checked: \(repo.path)")
                continue
            }
            guard new.isComplete else { continue }
            let commits = Dictionary(uniqueKeysWithValues: new.branches.map { ($0.name, $0.commit) })
            for branch in repo.branches where commits[branch.name] != branch.commit {
                let delta = GitBranchDelta(repositoryPath: repo.path, name: branch.name,
                                           beforeCommit: branch.commit, afterCommit: commits[branch.name])
                if delta.afterCommit == nil { missingBranches.append(delta) } else { changedBranches.append(delta) }
            }
        }
        return .init(passed: missing.isEmpty && modified.isEmpty && warnings.isEmpty && missingBranches.isEmpty && changedBranches.isEmpty,
                     checkedProtectedRootCount: before.protectedTargets.count, checkedProtectedFileCount: before.protectedFileCount,
                     missingProtectedPaths: missing.sorted(), modifiedProtectedPaths: modified.sorted(), addedProtectedPaths: added.sorted(),
                     checkedRepositoryCount: before.repositories.count, checkedBranchCount: before.branchCount,
                     missingBranches: missingBranches, changedBranches: changedBranches, warnings: Set(warnings).sorted())
    }
}
