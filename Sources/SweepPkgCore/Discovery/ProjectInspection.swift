import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ResourceReportScope: Codable, Sendable {
    public var target = "host"
    public var root: String
    public var path: String
    public var inputPath: String
}

public struct ResourceReportGap: Codable, Sendable {
    public var code: String
    public var subject: String
    public var reason: String
}

public struct ResourceReportFinding: Codable, Sendable {
    public var code: String
    public var severity: String
    public var subject: String
    public var message: String
    public var evidenceRefs: [String]
    public var suggestedAction: String?
}

public struct ResourceReportEvidence: Codable, Sendable {
    public var id: String
    public var basis: String
    public var source: String
    public var value: String?
    public var observedAt: String? = nil
}

public struct ResourceReportSummary: Codable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var readiness: String
}

public struct InspectedProject: Codable, Sendable {
    public var root: String
    public var ecosystems: [String]
    public var evidenceRefs: [String]
    public var workspaceRoot: String?
    public var repositoryRoot: String?
    public var worktreeRoot: String?
}

public struct ProjectInspectionDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "project_inspect"
    public let generatedAt: String
    public let tool = ToolInfo()
    public var scope: ResourceReportScope
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: ResourceReportSummary
    public var projectState: String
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

public enum ProjectInspectionError: LocalizedError {
    case invalidScope

    public var errorDescription: String? {
        "The project path must be inside the explicit root on the same filesystem."
    }
}

public struct ProjectInspector: Sendable {
    public init() {}

    public func inspect(path input: String, root explicitRoot: String? = nil) throws -> ProjectInspectionDocument {
        guard !input.isEmpty, explicitRoot?.isEmpty != true,
              !input.utf8.contains(0), explicitRoot?.utf8.contains(0) != true else {
            throw ProjectInspectionError.invalidScope
        }
        let requestedPath = URL(fileURLWithPath: input).path
        let requestedRoot = URL(fileURLWithPath: explicitRoot ?? input).path
        let path = canonicalPath(requestedPath) ?? requestedPath
        let root = canonicalPath(requestedRoot) ?? requestedRoot
        guard containsPath(root, path) else { throw ProjectInspectionError.invalidScope }
        let scope = ResourceReportScope(root: root, path: path, inputPath: input)
        var gaps = [ResourceReportGap]()
        var evidence = [ResourceReportEvidence]()
        var findings = [ResourceReportFinding]()
        var descriptors = [Int32]()
        defer { descriptors.forEach { close($0) } }

        func packageManifest(fd: Int32, directory: String) -> [String: Any]? {
            let source = directory + "/package.json"
            let data: Data
            do { data = try ProjectMarkerReader.readMarker("package.json", fd: fd) }
            catch ProjectReadError.changed {
                gaps.append(.init(code: "scan_changed", subject: source, reason: "The package manifest changed while it was being read."))
                return nil
            } catch {
                gaps.append(.init(code: "manifest_read_failed", subject: source,
                                  reason: "The package manifest could not be read within the size and file-type limits."))
                return nil
            }
            do {
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw ProjectReadError.unreadable
                }
                return object
            } catch {
                gaps.append(.init(code: "manifest_parse_failed", subject: source,
                                  reason: "The package manifest is not a JSON object."))
                return nil
            }
        }

        func unavailable(_ subject: String, code: String? = nil) -> ProjectInspectionDocument {
            let failureCode = code ?? Self.pathFailureCode(errno)
            return .init(generatedAt: SweepPkgJSON.timestamp(), scope: scope, coverage: "unavailable",
                  gaps: [.init(code: failureCode, subject: subject, reason: "The requested directory could not be read.")],
                  summary: .init(issueCount: 0, blockerCount: 0, gapCount: 1, readiness: "unknown"),
                  projectState: "unrecognized", blockerCodes: [], nextQuery: ["sweep-pkg", "project", "inspect", path, "--root", root, "--json"],
                  projects: [], findings: [], evidence: [])
        }

        let rootFD = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { return unavailable(root) }
        descriptors.append(rootFD)
        var rootInfo = stat()
        guard fstat(rootFD, &rootInfo) == 0 else { return unavailable(root) }
        guard rootInfo.st_mode & 0o444 != 0 else { return unavailable(root, code: "path_access_denied") }
        var directories = [root]
        let suffix = path == root ? "" : String(path.dropFirst(root == "/" ? 1 : root.count + 1))
        for component in suffix.split(separator: "/") {
            let fd = openat(descriptors.last!, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return unavailable(path) }
            descriptors.append(fd)
            var info = stat()
            guard fstat(fd, &info) == 0 else { return unavailable(path) }
            guard info.st_mode & 0o444 != 0 else { return unavailable(path, code: "path_access_denied") }
            guard info.st_dev == rootInfo.st_dev else { throw ProjectInspectionError.invalidScope }
            directories.append((directories.last! as NSString).appendingPathComponent(String(component)))
        }

        var projects = [InspectedProject]()
        var selectedIndex: Int?
        var knownRepository: String?
        var knownWorktree: String?
        var repositoryRefs = [String]()
        var repositoryBoundaryIndex: Int?
        var manifests = [Int: [String: Any]]()
        for index in directories.indices.reversed() {
            if let repositoryBoundaryIndex, index < repositoryBoundaryIndex { continue }
            let directory = directories[index]
            let fd = descriptors[index]
            var directoryBefore = stat()
            guard fstat(fd, &directoryBefore) == 0 else {
                gaps.append(.init(code: "directory_read_failed", subject: directory, reason: "Directory entries could not be read."))
                if index == directories.count - 1 { return unavailable(directory, code: "directory_read_failed") }
                continue
            }
            // Inspect only the supported names. Enumerating each ancestor repeats every sibling for each listed project.
            let probe = ProjectMarkers.inspect(fd: fd, directory: directory)
            let markerInfo = probe.markers
            gaps += probe.gaps
            defer {
                var after = stat()
                if fstat(fd, &after) != 0 || !ProjectMarkerReader.stable(directoryBefore, after) {
                    gaps.append(.init(code: "scan_changed", subject: directory, reason: "Directory entries changed during inspection."))
                }
                for (name, before) in markerInfo {
                    var after = stat()
                    if fstatat(fd, name, &after, AT_SYMLINK_NOFOLLOW) != 0 || !ProjectMarkerReader.stable(before, after) {
                        gaps.append(.init(code: "scan_changed", subject: directory + "/" + name,
                                          reason: "The project marker identity or metadata changed during inspection."))
                    }
                }
            }
            let names = Set(markerInfo.keys)
            if names.contains(".git") {
                repositoryBoundaryIndex = index
                do {
                    let git = try ProjectGitMetadata.read(directory: directory, fd: fd, scopeRoot: root, scopeFD: rootFD)
                    knownRepository = git.repositoryRoot
                    knownWorktree = git.worktreeRoot
                    for source in git.sources {
                        let id = "e\(evidence.count + 1)"
                        evidence.append(.init(id: id, basis: "observed", source: source, value: "repository_metadata"))
                        repositoryRefs.append(id)
                    }
                } catch let error as ProjectGitMetadata.Failure {
                    gaps.append(.init(code: error.code, subject: directory + "/.git",
                                      reason: "Repository metadata could not be verified inside the requested boundary."))
                }
            }
            guard selectedIndex == nil else {
                if names.contains("package.json") { manifests[index] = packageManifest(fd: fd, directory: directory) }
                continue
            }
            var ecosystems = Set<String>()
            var references = [String]()
            for (name, ecosystem) in ProjectMarkers.entries where names.contains(name) {
                let source = (directory as NSString).appendingPathComponent(name)
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                      info.st_mode & S_IFMT == S_IFREG else {
                    gaps.append(.init(code: "marker_not_regular", subject: source,
                                      reason: "Project markers must be ordinary files, without following links."))
                    continue
                }
                ecosystems.insert(ecosystem)
                let id = "e\(evidence.count + 1)"
                evidence.append(.init(id: id, basis: "observed", source: source, value: ecosystem))
                references.append(id)
                if name == "package.json" {
                    manifests[index] = packageManifest(fd: fd, directory: directory)
                }
                if name == "Cargo.toml" || name == "pyproject.toml" {
                    do {
                        let data = try ProjectMarkerReader.readMarker(name, fd: fd)
                        if TOMLLexicalCheck.isDefinitelyMalformed(data) {
                            gaps.append(.init(code: "manifest_parse_failed", subject: source,
                                              reason: "The TOML manifest contains malformed strings or delimiters. Full TOML validation was not performed."))
                        }
                    } catch ProjectReadError.changed {
                        gaps.append(.init(code: "scan_changed", subject: source, reason: "The manifest changed while it was being read."))
                    } catch {
                        gaps.append(.init(code: "manifest_read_failed", subject: source,
                                          reason: "The manifest could not be read within the size and file-type limits."))
                    }
                }
            }
            if !ecosystems.isEmpty {
                selectedIndex = index
                projects = [.init(root: directory, ecosystems: ecosystems.sorted(), evidenceRefs: references)]
            }
        }
        if let selectedIndex {
            projects[0].repositoryRoot = knownRepository
            projects[0].worktreeRoot = knownWorktree
            projects[0].evidenceRefs += repositoryRefs
            for index in directories.indices where index < selectedIndex {
                if let repositoryBoundaryIndex, index < repositoryBoundaryIndex { continue }
                guard let manifest = manifests[index] else { continue }
                let workspace: Any? = manifest["workspaces"]
                let patterns = workspace as? [String] ?? (workspace as? [String: Any])?["packages"] as? [String] ?? []
                let relative = String(projects[0].root.dropFirst(directories[index].count + 1))
                if patterns.contains(where: { Self.workspaceMatches($0, path: relative) }) {
                    projects[0].workspaceRoot = directories[index]
                    let source = directories[index] + "/package.json"
                    let id = "e\(evidence.count + 1)"
                    evidence.append(.init(id: id, basis: "declared", source: source, value: "workspace_membership"))
                    projects[0].evidenceRefs.append(id)
                }
            }
        } else {
            findings.append(.init(code: "project_unrecognized", severity: "info", subject: path,
                                  message: "No supported project marker was found within the requested boundary. Specify a project directory, or pass --root <workspace-directory> to search ancestors within that boundary.",
                                  evidenceRefs: [], suggestedAction: "specify_project_directory"))
            if let knownRepository {
                projects = [.init(root: path, ecosystems: [], evidenceRefs: repositoryRefs, repositoryRoot: knownRepository,
                                  worktreeRoot: knownWorktree)]
            }
        }
        gaps.sort { ($0.subject, $0.code) < ($1.subject, $1.code) }
        return .init(generatedAt: SweepPkgJSON.timestamp(), scope: scope, coverage: gaps.isEmpty ? "complete" : "partial",
                     gaps: gaps, summary: .init(issueCount: findings.count, blockerCount: 0, gapCount: gaps.count, readiness: "unknown"),
                     projectState: selectedIndex == nil ? "unrecognized" : "recognized", blockerCodes: [],
                     nextQuery: ["sweep-pkg", "project", "inspect", path, "--root", root, "--json"],
                     projects: projects, findings: findings, evidence: evidence)
    }

    private static func pathFailureCode(_ error: Int32) -> String {
        switch error {
        case ENOENT: "path_not_found"
        case EACCES, EPERM: "path_access_denied"
        case ENOTDIR: "path_not_directory"
        default: "path_read_failed"
        }
    }

    private static func workspaceMatches(_ pattern: String, path: String) -> Bool {
        let patternParts = pattern.split(separator: "/")
        let pathParts = path.split(separator: "/")
        guard patternParts.count == pathParts.count else { return false }
        return zip(patternParts, pathParts).allSatisfy { $0 == "*" || $0 == $1 }
    }
}
