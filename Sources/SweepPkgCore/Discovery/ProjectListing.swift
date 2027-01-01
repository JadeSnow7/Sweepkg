import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ProjectListingSummary: Encodable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var projectCount: Int
    public var readiness: String
}

public struct ProjectListingDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "project_list"
    public let generatedAt: String
    public let tool = ToolInfo()
    public var scope: ResourceReportScope
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: ProjectListingSummary
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public var projects: [InspectedProject]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?

    public func summarized() -> Self {
        var result = self
        result.projects = nil
        result.findings = nil
        result.evidence = nil
        return result
    }
}

public extension ProjectInspector {
    func list(root input: String) throws -> ProjectListingDocument {
        guard !input.isEmpty, !input.utf8.contains(0) else { throw ProjectInspectionError.invalidScope }
        let root = canonicalPath(input) ?? URL(fileURLWithPath: input).path
        let scope = ResourceReportScope(root: root, path: root, inputPath: input)
        var gaps = [ResourceReportGap]()
        var reports = [ProjectInspectionDocument]()
        let rootFD = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            let code: String
            switch errno {
            case ENOENT: code = "path_not_found"
            case EACCES, EPERM: code = "path_access_denied"
            case ENOTDIR: code = "path_not_directory"
            default: code = "path_read_failed"
            }
            return Self.listing(scope: scope, reports: [], gaps: [.init(code: code, subject: root, reason: "The requested root could not be read.")], unavailable: true)
        }
        defer { close(rootFD) }
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0, rootInfo.st_mode & 0o444 != 0 else {
            return Self.listing(scope: scope, reports: [], gaps: [.init(code: "path_access_denied", subject: root, reason: "The requested root has no readable directory entries.")], unavailable: true)
        }
        let skipped: Set<String> = [".git", ".venv", "venv", "node_modules", ".build", "target", "DerivedData"]

        func visit(_ fd: Int32, path: String, before: stat) {
            let names: [String]
            do { names = try directoryNames(descriptor: fd).sorted() }
            catch {
                gaps.append(.init(code: "directory_read_failed", subject: path, reason: "Directory entries could not be read."))
                return
            }
            let probe = ProjectMarkers.inspect(fd: fd, directory: path)
            gaps += probe.gaps
            if !ProjectMarkers.names.isDisjoint(with: probe.markers.keys) {
                do {
                    let report = try inspect(path: path, root: root)
                    reports.append(report)
                } catch {
                    gaps.append(.init(code: "scan_changed", subject: path, reason: "The project path changed during discovery."))
                }
            }
            // Directory identity handles aliases on case-insensitive filesystems while preserving distinct case-sensitive names.
            var excludedDirectories: [stat] = []
            for name in skipped.sorted() {
                var info = stat()
                if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    if info.st_mode & S_IFMT == S_IFDIR { excludedDirectories.append(info) }
                } else if errno != ENOENT {
                    gaps.append(.init(code: "directory_entry_read_failed", subject: path + "/" + name,
                                      reason: "An excluded directory alias could not be inspected."))
                }
            }
            for name in names where !skipped.contains(name) {
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    gaps.append(.init(code: errno == ENOENT ? "scan_changed" : "directory_entry_read_failed", subject: path + "/" + name,
                                      reason: "A directory entry could not be inspected during discovery."))
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                if excludedDirectories.contains(where: { $0.st_dev == info.st_dev && $0.st_ino == info.st_ino }) { continue }
                let childPath = path + "/" + name
                guard info.st_dev == rootInfo.st_dev else {
                    gaps.append(.init(code: "mount_skipped", subject: childPath, reason: "The directory belongs to another filesystem outside this scan boundary."))
                    continue
                }
                guard info.st_mode & 0o444 != 0 else {
                    gaps.append(.init(code: "directory_access_denied", subject: childPath, reason: "The directory has no readable entries."))
                    continue
                }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else {
                    let code = errno == EACCES || errno == EPERM ? "directory_access_denied" : "scan_changed"
                    gaps.append(.init(code: code, subject: childPath, reason: "The directory could not be opened during discovery."))
                    continue
                }
                var opened = stat()
                if fstat(child, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino {
                    visit(child, path: childPath, before: opened)
                } else {
                    gaps.append(.init(code: "scan_changed", subject: childPath, reason: "The directory identity changed during discovery."))
                }
                close(child)
            }
            var after = stat()
            if fstat(fd, &after) != 0 || !ProjectMarkerReader.stable(before, after) {
                gaps.append(.init(code: "scan_changed", subject: path, reason: "Directory entries changed during discovery."))
            }
        }
        visit(rootFD, path: root, before: rootInfo)
        return Self.listing(scope: scope, reports: reports, gaps: gaps, unavailable: false)
    }

    private struct EvidenceKey: Hashable {
        var basis: String
        var source: String
        var value: String?
    }

    private static func listing(scope: ResourceReportScope, reports: [ProjectInspectionDocument], gaps scanGaps: [ResourceReportGap], unavailable: Bool) -> ProjectListingDocument {
        var gaps = scanGaps + reports.flatMap(\.gaps)
        gaps.sort { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        gaps = gaps.enumerated().filter { index, gap in
            index == 0 || (gap.subject, gap.code, gap.reason) != (gaps[index - 1].subject, gaps[index - 1].code, gaps[index - 1].reason)
        }.map(\.element)
        var keys = Set<EvidenceKey>()
        for item in reports.flatMap({ $0.evidence ?? [] }) { keys.insert(.init(basis: item.basis, source: item.source, value: item.value)) }
        let sorted = keys.sorted { ($0.source, $0.basis, $0.value ?? "") < ($1.source, $1.basis, $1.value ?? "") }
        let identifiers = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.element, "e\($0.offset + 1)") })
        let evidence = sorted.map { ResourceReportEvidence(id: identifiers[$0]!, basis: $0.basis, source: $0.source, value: $0.value) }
        var projects = [String: InspectedProject]()
        var findings = [ResourceReportFinding]()
        for report in reports {
            let remapping = Dictionary(uniqueKeysWithValues: (report.evidence ?? []).map {
                ($0.id, identifiers[EvidenceKey(basis: $0.basis, source: $0.source, value: $0.value)]!)
            })
            for var project in report.projects ?? [] where report.projectState == "recognized" && project.root == report.scope.path {
                project.evidenceRefs = project.evidenceRefs.map { remapping[$0]! }
                projects[project.root] = project
            }
            for var finding in report.findings ?? [] {
                finding.evidenceRefs = finding.evidenceRefs.map { remapping[$0]! }
                findings.append(finding)
            }
        }
        findings.sort { ($0.severity, $0.subject, $0.code) < ($1.severity, $1.subject, $1.code) }
        let ordered = projects.values.sorted { $0.root < $1.root }
        return .init(generatedAt: SweepPkgJSON.timestamp(), scope: scope,
                     coverage: unavailable ? "unavailable" : gaps.isEmpty ? "complete" : "partial", gaps: gaps,
                     summary: .init(issueCount: findings.count, blockerCount: findings.filter { $0.severity == "blocker" }.count,
                                    gapCount: gaps.count, projectCount: ordered.count, readiness: "unknown"),
                     blockerCodes: Set(findings.filter { $0.severity == "blocker" }.map(\.code)).sorted(),
                     nextQuery: ["sweep-pkg", "project", "list", "--root", scope.root, "--json"],
                     projects: ordered, findings: findings, evidence: evidence)
    }
}
