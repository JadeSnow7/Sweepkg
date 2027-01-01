import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ProjectSpaceAccounting: Encodable, Sendable {
    public var pathBytes: Int64
    public var footprintBytes: Int64
    public var stableFootprintBytes: Int64?
    public var measurementComplete: Bool
    public var privateBytes: Int64?
    public var reclaimableSharedBytes: Int64?
    public var retainedSharedBytes: Int64?
    public var unresolvedBytes: Int64?
    public var estimatedImmediateReclaimBytes: Int64?
    public var confidenceReasons: [String]
}

public struct ProjectSpaceSummary: Encodable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var projectCount: Int
    public var fileCount: Int
    public var directoryEntryCount: Int
}

public struct ProjectSpaceResource: Encodable, Sendable, Identifiable {
    /// Multiple groups (e.g. source and unknown) can share a path without sharing a row ID.
    public let id: String
    public let resourceID: String
    public var projectRoot: String?
    public var worktreeRoot: String?
    public var category: String
    public var source: String
    public var pathBytes: Int64
    public var footprintBytes: Int64
    public var evidenceRefs: [String]
}

public struct ProjectSpaceSource: Encodable, Sendable {
    public var path: String
    public var projectRoot: String?
    public var worktreeRoot: String?
    public var category: String
    public var source: String
}

public struct ProjectSpaceSharedFile: Encodable, Sendable {
    public var device: UInt64
    public var inode: UInt64
    public var allocatedBytes: Int64
    public var linkCount: UInt64
    public var sources: [ProjectSpaceSource]
    public var evidenceRefs: [String]
}

public struct ProjectSpaceDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "project_size"
    public var generatedAt: String
    public let tool = ToolInfo()
    public var scope: ResourceReportScope
    public var scanRoot: String
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: ProjectSpaceSummary
    public var spaceAccounting: ProjectSpaceAccounting
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public var projects: [InspectedProject]?
    public var resources: [ProjectSpaceResource]?
    public var sharedFiles: [ProjectSpaceSharedFile]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?

    public func summarized() -> Self {
        var result = self
        result.projects = nil
        result.resources = nil
        result.sharedFiles = nil
        result.findings = nil
        result.evidence = nil
        return result
    }
}

// Retain actual file facts for other explicit-scope analyses without exposing a new public model.
struct ProjectSpaceEntry {
    var path: String
    var info: stat
    var allocation: FileAllocationEvidence
    var source: ProjectSpaceSource
    var identity: FileIdentity { FileIdentity(info) }
}

struct ProjectSpaceScan {
    var entries: [ProjectSpaceEntry]
    var projects: [InspectedProject]
    var gaps: [ResourceReportGap]
    var measurementComplete: Bool
    var projectEvidence: [String: [ResourceReportEvidence]] = [:]
}

public struct ProjectSpaceInspector: Sendable {
    public init() {}

    public func inspect(path: String, root: String? = nil) throws -> ProjectSpaceDocument {
        try Task.checkCancellation()
        let inspected = try ProjectInspector().inspect(path: path, root: root)
        let scanRoot = inspected.projects?.first?.root ?? inspected.scope.path
        var scan = ProjectSpaceScan(entries: [], projects: [], gaps: inspected.gaps, measurementComplete: false)
        if inspected.coverage != "unavailable" { scan = Self.scan(root: scanRoot, boundary: inspected.scope.root, initial: inspected) }
        try Task.checkCancellation()
        let document = Self.document(scope: inspected.scope, scanRoot: scanRoot, scan: scan,
                             unavailable: inspected.coverage == "unavailable" || scan.entries.isEmpty && !scan.measurementComplete)
        try Task.checkCancellation()
        return document
    }

    static func scan(root: String, boundary: String, initial: ProjectInspectionDocument) -> ProjectSpaceScan {
        var result = ProjectSpaceScan(entries: [], projects: [], gaps: initial.gaps, measurementComplete: true)
        var probe = FileAllocationProbe()
        let rootFD = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            result.gaps.append(.init(code: "path_read_failed", subject: root, reason: "The scan root could not be opened."))
            result.measurementComplete = false
            return result
        }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0 else {
            result.gaps.append(.init(code: "path_read_failed", subject: root, reason: "The scan root could not be inspected."))
            result.measurementComplete = false
            return result
        }
        var originals: [String: stat] = [:]
        var projects = [String: InspectedProject]()
        var cachePaths = Set<String>()
        func registerCaches(_ path: String) {
            cachePaths.formUnion(CacheCatalog(homeDirectory: path, platform: .current).rules.filter {
                $0.category == .packageCache || $0.category == .aiCache
            }.map(\.path))
        }
        registerCaches(root)
        func registerProject(_ project: InspectedProject, report: ProjectInspectionDocument) {
            projects[project.root] = project
            let refs = Set(project.evidenceRefs)
            result.projectEvidence[project.root] = (report.evidence ?? []).filter { refs.contains($0.id) }
        }
        if let project = initial.projects?.first { registerProject(project, report: initial) }

        func gap(_ code: String, _ path: String, _ reason: String) {
            result.gaps.append(.init(code: code, subject: path, reason: reason))
            result.measurementComplete = false
        }
        func walk(_ fd: Int32, path: String, info: stat, owner: InspectedProject?, resource: (category: String, source: String)?, verification: Bool) {
            if verification {
                guard let before = originals.removeValue(forKey: path), stable(before, info) else {
                    gap("scan_changed", path, "File identity, size, allocation, links or timestamps changed during scanning.")
                    return
                }
            } else { originals[path] = info }
            guard info.st_mode & 0o444 != 0, info.st_mode & 0o111 != 0 else {
                gap("directory_access_denied", path, "Directory entries cannot be read within the explicit scope.")
                return
            }
            let names: [String]
            do { names = try directoryNames(descriptor: fd).sorted() }
            catch { gap("directory_read_failed", path, "Directory entries could not be read."); return }
            var owner = owner
            if !verification, resource == nil, names.contains(".git") || !ProjectMarkers.names.isDisjoint(with: names) {
                if projects[path] == nil {
                    do {
                        let report = try ProjectInspector().inspect(path: path, root: boundary)
                        result.gaps += report.gaps
                        if let project = report.projects?.first, project.root == path { registerProject(project, report: report) }
                    } catch { gap("scan_changed", path, "The discovered project changed during inspection.") }
                }
                if let project = projects[path] { owner = project; registerCaches(path) }
            }
            if !verification { record(path: path, directoryFD: fd, name: ".", info: info, owner: owner, resource: resource) }
            for name in names {
                if Task.isCancelled { return }
                let childPath = path + "/" + name
                var childInfo = stat()
                guard fstatat(fd, name, &childInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
                    gap(errno == EACCES || errno == EPERM ? "entry_access_denied" : "scan_changed", childPath, "The directory entry could not be inspected.")
                    continue
                }
                guard childInfo.st_dev == rootInfo.st_dev else {
                    gap("mount_skipped", childPath, "Another filesystem lies outside the scan boundary.")
                    continue
                }
                let kind = childInfo.st_mode & S_IFMT
                let category = cachePaths.contains(childPath) ? "cache" : resourceCategory(name)
                let childResource = resource ?? category.map { (category: $0, source: childPath) }
                if kind == S_IFDIR {
                    let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard child >= 0 else {
                        gap(errno == EACCES || errno == EPERM ? "directory_access_denied" : "scan_changed", childPath, "The directory could not be opened without following links.")
                        continue
                    }
                    defer { close(child) }
                    var opened = stat()
                    if fstat(child, &opened) == 0, stable(childInfo, opened) {
                        walk(child, path: childPath, info: opened, owner: owner, resource: childResource, verification: verification)
                    } else { gap("scan_changed", childPath, "The directory identity changed before opening.") }
                } else {
                    if verification {
                        guard let before = originals.removeValue(forKey: childPath), stable(before, childInfo) else {
                            gap("scan_changed", childPath, "File identity, size, allocation, links or timestamps changed during scanning.")
                            continue
                        }
                    } else {
                        originals[childPath] = childInfo
                        record(path: childPath, directoryFD: fd, name: name, info: childInfo, owner: owner, resource: childResource)
                        if kind == S_IFLNK {
                            gap("directory_link_skipped", childPath, "The symbolic link is counted as an entry; its target is not read or followed.")
                        } else if kind != S_IFREG {
                            gap("special_file_skipped", childPath, "Only metadata was measured for this non-regular entry.")
                        } else if childInfo.st_mode & 0o444 == 0 {
                            gap("file_access_denied", childPath, "The file has no readable mode bits; only entry metadata was measured.")
                        }
                    }
                }
            }
            var after = stat()
            if fstat(fd, &after) != 0 || !stable(info, after) { gap("scan_changed", path, "Directory metadata changed while scanning its entries.") }
        }
        func record(path: String, directoryFD: Int32, name: String, info: stat, owner: InspectedProject?, resource: (category: String, source: String)?) {
            let category = resource?.category ?? (isSource(path) ? "source" : "unknown")
            let source = ProjectSpaceSource(path: path, projectRoot: owner?.root, worktreeRoot: owner?.worktreeRoot,
                                            category: category, source: resource?.source ?? owner?.root ?? root)
            let allocation = probe.read(directoryFD: directoryFD, name: name, info: info)
            result.entries.append(.init(path: path, info: info, allocation: allocation, source: source))
        }
        walk(rootFD, path: root, info: rootInfo, owner: projects[root], resource: nil, verification: false)
        // A cancelled pass must never expose unchecked data as complete to a synchronous caller.
        if Task.isCancelled {
            gap("scan_cancelled", root, "Project observation was cancelled.")
            return result
        }
        // readdir on dup shares its directory cursor; reopen for an independent verification pass.
        let verificationFD = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { if verificationFD >= 0 { close(verificationFD) } }
        var finalRoot = stat()
        if verificationFD >= 0, fstat(verificationFD, &finalRoot) == 0 {
            walk(verificationFD, path: root, info: finalRoot, owner: nil, resource: nil, verification: true)
        } else { gap("scan_changed", root, "The scan root became unavailable.") }
        if Task.isCancelled {
            gap("scan_cancelled", root, "Project verification was cancelled.")
            return result
        }
        for path in originals.keys.sorted() { gap("scan_changed", path, "The original entry was absent or could not be verified in the final scan.") }
        // The open root can survive unlinking; check its named entry as well.
        if fileInfo(root).map({ stable(rootInfo, $0) }) != true { gap("scan_changed", root, "The named scan root changed during scanning.") }
        result.projects = projects.values.sorted { $0.root < $1.root }
        return result
    }

    private static func stable(_ before: stat, _ after: stat) -> Bool {
        guard ProjectMarkerReader.stable(before, after), before.st_blocks == after.st_blocks, before.st_nlink == after.st_nlink else { return false }
        #if os(Linux)
        return before.st_ctim.tv_sec == after.st_ctim.tv_sec && before.st_ctim.tv_nsec == after.st_ctim.tv_nsec
        #else
        return before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        #endif
    }

    private static func resourceCategory(_ name: String) -> String? {
        if ["node_modules", ".venv", "venv", "vendor", "Pods", "Carthage"].contains(name) { return "dependency" }
        if [".build", "target", "dist", "build", "DerivedData", "out", ".next"].contains(name) { return "artifact" }
        if [".pytest_cache", "__pycache__", ".mypy_cache", ".ruff_cache", ".vite"].contains(name) { return "cache" }
        // Git metadata is measured but never interpreted as nested projects.
        if name == ".git" { return "unknown" }
        return nil
    }

    private static func isSource(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        return ProjectMarkers.names.contains(url.lastPathComponent) ||
            ["swift", "rs", "py", "js", "jsx", "ts", "tsx", "c", "h", "cpp", "m", "mm", "go", "java", "kt", "rb", "html", "css"].contains(url.pathExtension)
    }

    static func document(scope: ResourceReportScope, scanRoot: String, scan: ProjectSpaceScan, unavailable: Bool) -> ProjectSpaceDocument {
        var footprint = DiskFootprint()
        var shared = SharedSpaceIndex()
        var pathBytes: Int64 = 0
        var byIdentity = [FileIdentity: [ProjectSpaceEntry]]()
        var gaps = scan.gaps
        for entry in scan.entries {
            footprint.add(entry.info)
            pathBytes += entry.allocation.allocatedBytes
            byIdentity[entry.identity, default: []].append(entry)
            shared.record(path: entry.path, evidence: entry.allocation)
        }
        let estimate = shared.estimate()
        if estimate.hasAllocationGap {
            gaps.append(.init(code: "allocation_unresolved", subject: scanRoot, reason: estimate.reasons.joined(separator: "; ")))
        }
        gaps = gaps.sorted { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        gaps = gaps.enumerated().filter { index, value in
            index == 0 || (value.subject, value.code, value.reason) != (gaps[index - 1].subject, gaps[index - 1].code, gaps[index - 1].reason)
        }.map(\.element)
        var evidence = [ResourceReportEvidence]()
        func evidenceRef(source: String, value: String) -> String {
            let id = "e\(evidence.count + 1)"
            evidence.append(.init(id: id, basis: "observed", source: source, value: value))
            return id
        }
        var projectList = scan.projects
        for index in projectList.indices {
            // Keep the inspector's accepted markers and relationship evidence; directory entries alone are not project evidence.
            projectList[index].evidenceRefs = scan.projectEvidence[projectList[index].root]!.map { item in
                var mapped = item
                mapped.id = "e\(evidence.count + 1)"
                evidence.append(mapped)
                return mapped.id
            }
        }
        struct ResourceKey: Hashable { var project: String?; var worktree: String?; var category: String; var source: String }
        var groups = [ResourceKey: [ProjectSpaceEntry]]()
        for entry in scan.entries {
            let source = entry.source
            groups[.init(project: source.projectRoot, worktree: source.worktreeRoot, category: source.category, source: source.source), default: []].append(entry)
        }
        let resources = groups.keys.sorted { ($0.project ?? "", $0.category, $0.source) < ($1.project ?? "", $1.category, $1.source) }.map { key in
            let entries = groups[key]!
            var local = DiskFootprint()
            entries.forEach { local.add($0.info) }
            let ref = evidenceRef(source: key.source, value: "\(entries.count) entries; path bytes \(entries.reduce(0) { $0 + $1.allocation.allocatedBytes }); unique bytes \(local.physicalBytes)")
            let id = ResourceIdentity.group(project: key.project, worktree: key.worktree, category: key.category, source: key.source)
            return ProjectSpaceResource(id: id, resourceID: ResourceIdentity.path(key.source),
                                        projectRoot: key.project, worktreeRoot: key.worktree, category: key.category, source: key.source,
                pathBytes: entries.reduce(0) { $0 + $1.allocation.allocatedBytes }, footprintBytes: local.physicalBytes, evidenceRefs: [ref])
        }
        let sharedFiles = byIdentity.keys.filter { byIdentity[$0]!.count > 1 || byIdentity[$0]![0].allocation.linkCount > 1 && byIdentity[$0]![0].allocation.isRegular }.sorted { ($0.dev, $0.ino) < ($1.dev, $1.ino) }.map { identity in
            let entries = byIdentity[identity]!.sorted { $0.path < $1.path }
            let first = entries[0]
            let ref = evidenceRef(source: first.path, value: "device \(identity.dev); inode \(identity.ino); links \(first.allocation.linkCount); observed names \(entries.count)")
            return ProjectSpaceSharedFile(device: identity.dev, inode: identity.ino, allocatedBytes: first.allocation.allocatedBytes,
                linkCount: first.allocation.linkCount, sources: entries.map(\.source), evidenceRefs: [ref])
        }
        var reasons = estimate.reasons
        if !scan.measurementComplete { reasons.append("The scan changed or contains unreadable or excluded entries; only observed occupancy is shown.") }
        let stable = scan.measurementComplete
        let accounting = ProjectSpaceAccounting(pathBytes: pathBytes, footprintBytes: footprint.physicalBytes,
            stableFootprintBytes: stable ? footprint.physicalBytes : nil, measurementComplete: stable,
            privateBytes: stable ? estimate.privateBytes : nil, reclaimableSharedBytes: stable ? estimate.reclaimableSharedBytes : nil,
            retainedSharedBytes: stable ? estimate.retainedSharedBytes : nil, unresolvedBytes: stable ? estimate.unresolvedBytes : nil,
            estimatedImmediateReclaimBytes: nil, confidenceReasons: reasons.sorted())
        return .init(generatedAt: SweepPkgJSON.timestamp(), scope: scope, scanRoot: scanRoot,
            coverage: unavailable ? "unavailable" : gaps.isEmpty ? "complete" : "partial", gaps: gaps,
            summary: .init(issueCount: 0, blockerCount: 0, gapCount: gaps.count, projectCount: projectList.count,
                           fileCount: footprint.fileCount, directoryEntryCount: scan.entries.count),
            spaceAccounting: accounting, blockerCodes: [], nextQuery: ["sweep-pkg", "project", "size", scope.path, "--root", scope.root, "--json"],
            projects: projectList, resources: resources, sharedFiles: sharedFiles, findings: [], evidence: evidence)
    }
}
