import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ProjectCommandCandidate: Codable, Sendable {
    public var path: String
    public var status: String
    public var linkTarget: String?
    public var installationSource: String?
}

public struct ProjectToolResolution: Codable, Sendable {
    public var name: String
    public var searchPath: [String]
    public var candidates: [ProjectCommandCandidate]
    public var selectedPath: String?
    public var version: String?
    public var evidenceRefs: [String]
}

public struct ProjectEnvironmentDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public var kind: String
    public var generatedAt: String
    public let tool = ToolInfo()
    public var scope: ResourceReportScope
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: ResourceReportSummary
    public var projectState: String
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public var projects: [InspectedProject]?
    public var tools: [ProjectToolResolution]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?

    public func summarized() -> Self {
        var result = self
        result.projects = nil
        result.tools = nil
        result.findings = nil
        result.evidence = nil
        return result
    }
}

public enum ProjectEnvironmentError: LocalizedError {
    case invalidTool
    public var errorDescription: String? { "Tool must be a single command name containing only letters, digits, dots, underscores, or hyphens." }
}

public struct ProjectEnvironmentInspector: Sendable {
    public init() {}

    public func inspect(path: String, root: String? = nil, tool requestedTool: String? = nil,
                        searchPath: String? = ProcessInfo.processInfo.environment["PATH"],
                        currentDirectory: String = FileManager.default.currentDirectoryPath) throws -> ProjectEnvironmentDocument {
        if let requestedTool {
            guard !requestedTool.isEmpty, requestedTool != ".", requestedTool != "..",
                  requestedTool.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                      || (48...57).contains($0) || [45, 46, 95].contains($0) }) else {
                throw ProjectEnvironmentError.invalidTool
            }
        }
        let project = try ProjectInspector().inspect(path: path, root: root)
        let collector = EnvironmentCollector(project: project)
        let ecosystemTools = ["python": "python3", "node": "node", "swift": "swift", "rust": "rustc"]
        let ecosystems = project.projects?.first?.ecosystems ?? []
        let names = requestedTool.map { [$0] } ?? ecosystems.compactMap { ecosystemTools[$0] }.sorted()
        let projectRoot = project.projects?.first?.root ?? project.scope.path
        let fd = project.coverage == "unavailable" ? -1 : open(projectRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        defer { if fd >= 0 { close(fd) } }
        if project.coverage != "unavailable", fd < 0 {
            collector.gap("project_read_failed", projectRoot, "The identified project directory could not be opened.")
        }
        var resolutions = [ProjectToolResolution]()
        if project.coverage != "unavailable" {
            for name in names {
                let firstFact = collector.evidence.count
                let ecosystem = ecosystems.first { ecosystemTools[$0] == name || ($0 == "python" && name == "python") }
                var resolution = collector.resolve(name: name, searchPath: searchPath, cwd: currentDirectory)
                var requirements = [String]()
                if fd >= 0 {
                    requirements = collector.declarations(name: name, fd: fd, root: projectRoot)
                    if name == "python" || name == "python3" {
                        collector.pythonEnvironment(fd: fd, root: projectRoot, resolution: &resolution)
                    }
                }
                let markerNames = ProjectMarkers.entries.filter { $0.ecosystem == ecosystem }.map(\.name)
                let refs = collector.evidence.dropFirst(firstFact).map(\.id)
                    + (project.evidence ?? []).filter { markerNames.contains(URL(fileURLWithPath: $0.source).lastPathComponent) }.map(\.id)
                if resolution.selectedPath == nil {
                    if collector.searchFailed.contains(name) {
                        collector.gap("command_selection_unknown", name, "Unreadable search entries prevent confirming command absence.")
                    } else if ecosystem == nil {
                        collector.finding("command_not_found", "info", name, "The explicitly requested command is absent; no project requirement for it was identified.", refs, nil)
                    } else {
                        collector.finding("required_tool_missing", "blocker", name, "The required command is absent from this invocation's PATH.", refs, "check_project_runtime")
                    }
                } else {
                    if let version = resolution.version, !requirements.isEmpty,
                       !collector.conflicting.contains(name) {
                        let actual = version.split(separator: ".")
                        if requirements.contains(where: { requirement in
                            zip(actual, requirement.split(separator: ".")).contains { $0 != $1 }
                        }) {
                            collector.finding("runtime_version_mismatch", "blocker", name, "The verified local interpreter version does not satisfy the declared version prefix.", refs, "select_project_interpreter")
                        } else if requirements.allSatisfy({ EnvironmentCollector.matches(version, requirement: $0) }) {
                            collector.passed += 1
                        } else {
                            collector.gap("runtime_version_unknown", name, "The known interpreter version prefix has insufficient precision to verify the full requirement.")
                        }
                    } else {
                        collector.gap("runtime_version_unknown", name, "Metadata alone does not verify the selected command's runtime version; dynamic dispatch and shell aliases are not evaluated.")
                    }
                }
                resolutions.append(resolution)
            }
        }
        if names.isEmpty, project.coverage != "unavailable" {
            collector.gap("requirements_unknown", projectRoot, "No supported project runtime requirement was identified.")
        }
        let findings = collector.findings.sorted {
            let rank = ["blocker": 0, "warning": 1, "info": 2]
            if $0.severity != $1.severity { return rank[$0.severity, default: 3] < rank[$1.severity, default: 3] }
            return ($0.subject, $0.code) < ($1.subject, $1.code)
        }
        let gaps = collector.gaps.sorted { ($0.subject, $0.code) < ($1.subject, $1.code) }
        let blockers = findings.filter { $0.severity == "blocker" }
        let readiness = !blockers.isEmpty ? "blocked" : (!gaps.isEmpty || collector.passed == 0 ? "unknown" : "checks_passed")
        let coverage = project.coverage == "unavailable" ? "unavailable" : (gaps.isEmpty ? "complete" : "partial")
        let command = requestedTool == nil ? "doctor" : "why"
        var query = ["sweep-pkg", "project", command, project.scope.path, "--root", project.scope.root]
        if let requestedTool { query += ["--tool", requestedTool] }
        query.append("--json")
        return .init(kind: "project_" + command, generatedAt: SweepPkgJSON.timestamp(), scope: project.scope,
                     coverage: coverage, gaps: gaps,
                     summary: .init(issueCount: findings.count,
                                    blockerCount: blockers.count, gapCount: gaps.count, readiness: readiness),
                     projectState: project.projectState, blockerCodes: Array(Set(blockers.map(\.code))).sorted(),
                     nextQuery: query, projects: project.projects, tools: resolutions, findings: findings,
                     evidence: collector.evidence)
    }
}

private final class EnvironmentCollector {
    var gaps: [ResourceReportGap]
    var findings: [ResourceReportFinding]
    var evidence: [ResourceReportEvidence]
    var passed = 0
    var conflicting = Set<String>()
    var searchFailed = Set<String>()

    init(project: ProjectInspectionDocument) {
        gaps = project.gaps
        findings = project.findings ?? []
        evidence = project.evidence ?? []
    }
    func gap(_ code: String, _ subject: String, _ reason: String) {
        gaps.append(.init(code: code, subject: subject, reason: reason))
    }
    @discardableResult func fact(_ basis: String, _ source: String, _ value: String?) -> String {
        let id = "e\(evidence.count + 1)"
        evidence.append(.init(id: id, basis: basis, source: source, value: value))
        return id
    }
    func finding(_ code: String, _ severity: String, _ subject: String, _ message: String, _ refs: [String], _ action: String?) {
        findings.append(.init(code: code, severity: severity, subject: subject, message: message,
                              evidenceRefs: Array(Set(refs)).sorted(), suggestedAction: action))
    }

    // Only project configuration is read. Every nested component is opened without following links.
    func read(_ name: String, fd: Int32, root: String) -> String? {
        var current = dup(fd)
        guard current >= 0 else { gap("configuration_read_failed", root + "/" + name, "The configuration could not be opened."); return nil }
        defer { close(current) }
        let parts = name.split(separator: "/").map(String.init)
        for part in parts.dropLast() {
            var info = stat()
            if fstatat(current, part, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT { return nil }
            let next = openat(current, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { gap("configuration_read_failed", root + "/" + name, "The configuration parent is unreadable or a link."); return nil }
            var parentInfo = stat()
            var nextInfo = stat()
            guard fstat(current, &parentInfo) == 0, fstat(next, &nextInfo) == 0,
                  parentInfo.st_dev == nextInfo.st_dev, nextInfo.st_mode & 0o444 != 0 else {
                close(next)
                gap("configuration_read_failed", root + "/" + name, "The configuration parent is outside the readable filesystem boundary.")
                return nil
            }
            close(current)
            current = next
        }
        let last = parts.last!
        var info = stat()
        if fstatat(current, last, &info, AT_SYMLINK_NOFOLLOW) != 0, errno == ENOENT { return nil }
        do {
            let data = try ProjectMarkerReader.readMarker(last, fd: current)
            guard let text = String(data: data, encoding: .utf8), !text.contains("\0") else { throw ProjectReadError.unreadable }
            return text
        } catch ProjectReadError.changed {
            gap("scan_changed", root + "/" + name, "The configuration changed during the read.")
        } catch {
            gap("configuration_read_failed", root + "/" + name, "The configuration is unreadable, oversized, linked, or not a regular UTF-8 file.")
        }
        return nil
    }

    static func numeric(_ value: String) -> String? {
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil }) else { return nil }
        return parts.map { String(Int($0)!) }.joined(separator: ".")
    }
    static func matches(_ version: String, requirement: String) -> Bool {
        let actual = version.split(separator: ".")
        let expected = requirement.split(separator: ".")
        return actual.count >= expected.count && Array(actual.prefix(expected.count)) == expected
    }
    func requirement(_ text: String, source: String, into values: inout [String]) {
        if let value = Self.numeric(text) {
            values.append(value)
            fact("declared", source, value)
        } else {
            gap("requirement_unverified", source, "The declaration is dynamic, complex, or outside the supported numeric version-prefix grammar.")
        }
    }
    func declarations(name: String, fd: Int32, root: String) -> [String] {
        var values = [String]()
        if name == "python" || name == "python3" {
            if let text = read(".python-version", fd: fd, root: root) { requirement(text, source: root + "/.python-version", into: &values) }
            if let text = read("pyproject.toml", fd: fd, root: root), text.contains("requires-python") {
                gap("requirement_unverified", root + "/pyproject.toml", "Python range declarations are not statically solved.")
            }
        } else if name == "node" {
            if let text = read(".nvmrc", fd: fd, root: root) { requirement(text, source: root + "/.nvmrc", into: &values) }
            if let text = read("package.json", fd: fd, root: root), let data = text.data(using: .utf8) {
                do {
                    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProjectReadError.unreadable }
                    if let engines = object["engines"] as? [String: Any], let raw = engines["node"] {
                        if let value = raw as? String { requirement(value, source: root + "/package.json#engines.node", into: &values) }
                        else { gap("requirement_unverified", root + "/package.json#engines.node", "The Node requirement is not a version string.") }
                    }
                } catch {
                    // The project inspector already records invalid package JSON without exposing parser errors.
                    if !gaps.contains(where: { $0.subject == root + "/package.json" }) {
                        gap("manifest_parse_failed", root + "/package.json", "The package manifest is not a JSON object.")
                    }
                }
            }
            for (file, manager) in [("package-lock.json", "npm"), ("npm-shrinkwrap.json", "npm"), ("yarn.lock", "yarn"), ("pnpm-lock.yaml", "pnpm"), ("bun.lock", "bun"), ("bun.lockb", "bun")] {
                var info = stat()
                if fstatat(fd, file, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    fact("observed", root + "/" + file, manager + " lockfile present; installation unverified")
                } else if errno != ENOENT { gap("lockfile_metadata_failed", root + "/" + file, "The lockfile entry could not be inspected.") }
            }
        } else if name == "swift" {
            if let text = read("Package.swift", fd: fd, root: root) {
                let first = text.components(separatedBy: .newlines).first ?? ""
                let prefix = "// swift-tools-version:"
                if first.hasPrefix(prefix), let value = Self.numeric(String(first.dropFirst(prefix.count))) {
                    fact("declared", root + "/Package.swift#swift-tools-version", value)
                } else { gap("requirement_unverified", root + "/Package.swift", "No supported Swift tools-version header was found.") }
            }
        } else if name == "rustc" {
            for file in ["rust-toolchain", "rust-toolchain.toml"] {
                guard let text = read(file, fd: fd, root: root) else { continue }
                let channel: String?
                if file.hasSuffix(".toml") {
                    channel = Self.rustChannel(text)
                } else { channel = text.trimmingCharacters(in: .whitespacesAndNewlines) }
                if let channel, let numeric = Self.numeric(channel) { fact("declared", root + "/" + file, numeric) }
                else if let channel, ["stable", "beta", "nightly"].contains(channel) { fact("declared", root + "/" + file, channel) }
                else { gap("requirement_unverified", root + "/" + file, "The Rust toolchain declaration could not be statically verified.") }
            }
        }
        for lhs in values.indices {
            for rhs in values.indices where rhs > lhs {
                let shorter = values[lhs].split(separator: ".").count <= values[rhs].split(separator: ".").count ? values[lhs] : values[rhs]
                let longer = shorter == values[lhs] ? values[rhs] : values[lhs]
                if !Self.matches(longer, requirement: shorter), conflicting.insert(name).inserted {
                    gap("conflicting_requirements", name, "The declared numeric version prefixes contradict each other; no runtime mismatch is inferred from them.")
                }
            }
        }
        return values
    }

    private static func rustChannel(_ text: String) -> String? {
        var section = ""
        var result: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { section = line; continue }
            if section == "[toolchain]", line.hasPrefix("channel") {
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, parts[0] == "channel", result == nil else { return nil }
                let value = parts[1]
                guard value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote else { return nil }
                result = String(value.dropFirst().dropLast())
            }
        }
        return result
    }

    func pythonEnvironment(fd: Int32, root: String, resolution: inout ProjectToolResolution) {
        guard let cfg = read(".venv/pyvenv.cfg", fd: fd, root: root) else { return }
        let versionFields = cfg.components(separatedBy: .newlines).compactMap { line -> String? in
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, parts[0] == "version" else { return nil }
            return parts[1]
        }
        guard versionFields.count == 1, let version = Self.numeric(versionFields[0]) else {
            gap("virtual_environment_version_unknown", root + "/.venv/pyvenv.cfg", "The virtual environment has no single supported version field.")
            return
        }
        let ref = fact("declared", root + "/.venv/pyvenv.cfg", version)
        let local = root + "/.venv/bin/" + resolution.name
        let venv = openat(fd, ".venv", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard venv >= 0 else {
            gap("virtual_environment_interpreter_unknown", local, "The virtual environment directory could not be reopened without following links.")
            return
        }
        defer { close(venv) }
        let bin = openat(venv, "bin", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard bin >= 0 else { gap("virtual_environment_interpreter_unknown", local, "The virtual environment interpreter directory could not be verified."); return }
        defer { close(bin) }
        var projectInfo = stat()
        var venvInfo = stat()
        var binInfo = stat()
        guard fstat(fd, &projectInfo) == 0, fstat(venv, &venvInfo) == 0, fstat(bin, &binInfo) == 0,
              projectInfo.st_dev == venvInfo.st_dev, projectInfo.st_dev == binInfo.st_dev,
              venvInfo.st_mode & 0o444 != 0, binInfo.st_mode & 0o444 != 0 else {
            gap("virtual_environment_interpreter_unknown", local, "The interpreter directory is outside the readable project filesystem boundary.")
            return
        }
        var info = stat()
        guard fstatat(bin, resolution.name, &info, 0) == 0, info.st_mode & S_IFMT == S_IFREG,
              faccessat(bin, resolution.name, X_OK, 0) == 0 else {
            gap("virtual_environment_interpreter_unknown", local, "The matching local interpreter is missing or not executable.")
            return
        }
        let interpreterRef = fact("observed", local, "Executable project interpreter entry; metadata only")
        var selectedDirectoryInfo = stat()
        let selectedDirectory = resolution.selectedPath.map { String($0.dropLast(resolution.name.count + 1)) }
        if let selectedDirectory, fstat(bin, &binInfo) == 0,
           stat(selectedDirectory, &selectedDirectoryInfo) == 0,
           binInfo.st_dev == selectedDirectoryInfo.st_dev, binInfo.st_ino == selectedDirectoryInfo.st_ino {
            resolution.version = version
            resolution.evidenceRefs += [ref, interpreterRef]
            resolution.evidenceRefs.append(fact("inferred", local, "Project pyvenv.cfg version associated with the selected local interpreter; interpreter not executed"))
        } else {
            finding("project_interpreter_available", "info", resolution.name, "A project interpreter is available for this invocation.", [ref, interpreterRef], "select_project_interpreter")
        }
    }

    func resolve(name: String, searchPath: String?, cwd: String) -> ProjectToolResolution {
        guard let searchPath else {
            searchFailed.insert(name)
            gap("search_path_unavailable", name, "PATH is unset; no implicit system fallback was searched.")
            return .init(name: name, searchPath: [], candidates: [], evidenceRefs: [])
        }
        let directories = searchPath.split(separator: ":", omittingEmptySubsequences: false).map {
            $0.isEmpty ? cwd : ($0.hasPrefix("/") ? String($0) : cwd + "/" + $0)
        }
        var result = ProjectToolResolution(name: name, searchPath: [], candidates: [], evidenceRefs: [])
        for directory in directories {
            let path = directory + "/" + name
            var entry = stat()
            guard lstat(path, &entry) == 0 else {
                result.searchPath.append("<no candidate>")
                if errno != ENOENT && errno != ENOTDIR {
                    searchFailed.insert(name)
                    gap("command_metadata_failed", path, "The command search entry could not be inspected.")
                }
                continue
            }
            result.searchPath.append(directory)
            let isLink = entry.st_mode & S_IFMT == S_IFLNK
            var targetInfo = stat()
            let targetOK = stat(path, &targetInfo) == 0
            let targetError = errno
            let executable = targetOK && targetInfo.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0
            let status: String
            if isLink && !targetOK {
                status = "broken_link"
                if targetError != ENOENT && targetError != ENOTDIR && targetError != ELOOP {
                    searchFailed.insert(name)
                    gap("command_metadata_failed", path, "The linked command target could not be inspected.")
                }
            } else if executable {
                status = result.selectedPath == nil ? "selected" : "shadowed"
                if result.selectedPath == nil { result.selectedPath = path }
            } else { status = "not_executable" }
            let target: String?
            if isLink, let pointer = realpath(path, nil) { target = String(cString: pointer); free(pointer) }
            else { target = nil }
            let sourcePath = target ?? path
            let source = [("/.nvm/", "nvm"), ("/.pyenv/", "pyenv"), ("/.asdf/", "asdf"),
                          ("/.rustup/", "rustup"), ("/Cellar/", "homebrew"), ("/.venv/", "project_virtual_environment")]
                .first { sourcePath.contains($0.0) }?.1
            result.candidates.append(.init(path: path, status: status, linkTarget: target, installationSource: source))
            result.evidenceRefs.append(fact("resolved", path, status))
        }
        if result.selectedPath == nil {
            result.evidenceRefs.append(fact("resolved", name, "No executable candidate found in the supplied PATH; searched \(directories.count) entries"))
        }
        return result
    }
}
