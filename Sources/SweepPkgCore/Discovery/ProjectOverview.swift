import Foundation

public enum ProjectOverviewSection: String, CaseIterable, Sendable {
    case environment, activity, space
}

public struct ProjectOverviewSections: Encodable, Sendable {
    public var environment: ProjectEnvironmentDocument?
    public var activity: SystemResourceDocument?
    public var space: ProjectSpaceDocument?
}

/// Adds opt-in sections without changing the original inspection model or default wire format.
public struct ProjectOverviewDocument: Encodable, Sendable {
    public var inspection: ProjectInspectionDocument
    public var sections: ProjectOverviewSections

    public func encode(to encoder: Encoder) throws {
        try inspection.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sections, forKey: .sections)
    }

    private enum CodingKeys: String, CodingKey { case sections }

    public func summarized() -> Self {
        var result = self
        result.inspection = inspection.summarized()
        result.sections.environment = sections.environment?.summarized()
        result.sections.activity = sections.activity?.summarized()
        result.sections.space = sections.space?.summarized()
        return result
    }
}

public struct ProjectOverviewInspector: Sendable {
    public init() {}

    public func inspect(path: String, root: String? = nil, include: [ProjectOverviewSection], pids: [Int32]? = nil) async throws -> ProjectOverviewDocument {
        guard !include.isEmpty, pids?.isEmpty != true, pids?.allSatisfy({ $0 > 0 }) != false,
              pids == nil || include.contains(.activity) else { throw ProjectInspectionError.invalidScope }
        var project = try ProjectInspector().inspect(path: path, root: root)
        let selection = Set(include)
        var sections = ProjectOverviewSections()
        let projectRoot = project.projects?.first?.root ?? project.scope.path
        // Activity association is confined to the selected project, not sibling projects in the ancestor boundary.
        if selection.contains(.environment) {
            var report = try ProjectEnvironmentInspector().inspect(path: path, root: root)
            let namespace = OverviewEvidenceNamespace("environment")
            report.evidence = namespace.evidence(report.evidence)
            report.findings = namespace.findings(report.findings)
            report.projects = namespace.projects(report.projects)
            report.tools = report.tools?.map { tool in
                var tool = tool
                tool.evidenceRefs = namespace.refs(tool.evidenceRefs)
                return tool
            }
            sections.environment = report
        }
        if selection.contains(.activity) {
            var report: SystemResourceDocument
            if project.coverage == "unavailable" {
                var query = ["sweep-pkg", "system", "activity", "--root", projectRoot]
                for pid in Set(pids ?? []).sorted() { query += ["--pid", String(pid)] }
                query.append("--json")
                // An unavailable project is not permission to collect unrelated host observations.
                report = .init(kind: "system_activity", generatedAt: SweepPkgJSON.timestamp(),
                    scope: .init(root: projectRoot, pids: pids.map { Array(Set($0)).sorted() },
                                 visibility: pids == nil ? "all_visible_processes" : "explicit_pids"),
                    coverage: "unavailable", gaps: project.gaps,
                    summary: .init(issueCount: 0, gapCount: project.gaps.count, processCount: 0, bindingCount: 0,
                                   exclusiveCount: 0, sharedCount: 0, unattributedCount: 0),
                    nextQuery: query, processes: [], bindings: [], evidence: [], findings: [])
            } else {
                report = try await SystemResourceInspector().activity(root: projectRoot, pids: pids)
            }
            let namespace = OverviewEvidenceNamespace("activity")
            report.evidence = namespace.evidence(report.evidence)
            report.findings = namespace.findings(report.findings)
            report.processes = report.processes?.map { process in
                var process = process
                process.evidenceRefs = namespace.refs(process.evidenceRefs)
                return process
            }
            report.bindings = report.bindings?.map { binding in
                var binding = binding
                binding.evidenceRefs = namespace.refs(binding.evidenceRefs)
                return binding
            }
            sections.activity = report
        }
        if selection.contains(.space) {
            var report = try ProjectSpaceInspector().inspect(path: path, root: root)
            let namespace = OverviewEvidenceNamespace("space")
            report.evidence = namespace.evidence(report.evidence)
            report.findings = namespace.findings(report.findings)
            report.projects = namespace.projects(report.projects)
            report.resources = report.resources?.map { resource in
                var resource = resource
                resource.evidenceRefs = namespace.refs(resource.evidenceRefs)
                return resource
            }
            report.sharedFiles = report.sharedFiles?.map { file in
                var file = file
                file.evidenceRefs = namespace.refs(file.evidenceRefs)
                return file
            }
            sections.space = report
        }
        let namespace = OverviewEvidenceNamespace("project")
        project.evidence = namespace.evidence(project.evidence)
        project.projects = namespace.projects(project.projects)
        project.findings = namespace.findings(project.findings)
        // The report-wide index resolves every reference, including references inside sections.
        // Keep one definition per ID; section timestamps describe their own collection windows.
        func observed(_ evidence: [ResourceReportEvidence]?, at timestamp: String) -> [ResourceReportEvidence] {
            (evidence ?? []).map { value in
                var value = value
                if value.observedAt == nil { value.observedAt = timestamp }
                return value
            }
        }
        var evidence: [ResourceReportEvidence] = project.evidence ?? []
        evidence.append(contentsOf: observed(sections.environment?.evidence, at: sections.environment?.generatedAt ?? project.generatedAt))
        evidence.append(contentsOf: observed(sections.activity?.evidence, at: sections.activity?.generatedAt ?? project.generatedAt))
        evidence.append(contentsOf: observed(sections.space?.evidence, at: sections.space?.generatedAt ?? project.generatedAt))
        project.evidence = evidence
        sections.environment?.evidence = nil
        sections.activity?.evidence = nil
        sections.space?.evidence = nil
        var gaps: [ResourceReportGap] = project.gaps
        gaps.append(contentsOf: sections.environment?.gaps ?? [])
        gaps.append(contentsOf: sections.activity?.gaps ?? [])
        gaps.append(contentsOf: sections.space?.gaps ?? [])
        var seenGaps = Set<[String]>()
        gaps = gaps.filter { seenGaps.insert([$0.code, $0.subject, $0.reason]).inserted }
            .sorted { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        var allFindings: [ResourceReportFinding] = project.findings ?? []
        allFindings.append(contentsOf: sections.environment?.findings ?? [])
        allFindings.append(contentsOf: sections.activity?.findings ?? [])
        allFindings.append(contentsOf: sections.space?.findings ?? [])
        var findings = [ResourceReportFinding]()
        for finding in allFindings {
            if let index = findings.firstIndex(where: { $0.code == finding.code && $0.subject == finding.subject && $0.severity == finding.severity }) {
                findings[index].evidenceRefs = Array(Set(findings[index].evidenceRefs + finding.evidenceRefs)).sorted()
            } else { findings.append(finding) }
        }
        let severity = ["blocker": 0, "warning": 1, "info": 2]
        findings.sort {
            if $0.severity != $1.severity { return severity[$0.severity, default: 3] < severity[$1.severity, default: 3] }
            return ($0.subject, $0.code) < ($1.subject, $1.code)
        }
        let blockers = findings.filter { $0.severity == "blocker" }
        let coverages = [project.coverage, sections.environment?.coverage, sections.activity?.coverage, sections.space?.coverage].compactMap { $0 }
        project.coverage = project.coverage == "unavailable" ? "unavailable" : coverages.allSatisfy({ $0 == "complete" }) ? "complete" : "partial"
        project.gaps = gaps
        project.findings = findings
        project.blockerCodes = Array(Set(blockers.map(\.code))).sorted()
        // Recognition and space occupancy cannot prove runtime readiness; only environment checks can.
        let readiness = !blockers.isEmpty ? "blocked" : !gaps.isEmpty ? "unknown" : sections.environment?.summary.readiness ?? "unknown"
        project.summary = .init(issueCount: findings.count, blockerCount: blockers.count, gapCount: gaps.count, readiness: readiness)
        project.nextQuery = ["sweep-pkg", "project", "inspect", project.scope.path, "--root", project.scope.root]
        for section in ProjectOverviewSection.allCases where selection.contains(section) { project.nextQuery += ["--include", section.rawValue] }
        for pid in Set(pids ?? []).sorted() { project.nextQuery += ["--pid", String(pid)] }
        project.nextQuery.append("--json")
        return .init(inspection: project, sections: sections)
    }
}

private struct OverviewEvidenceNamespace {
    let prefix: String
    init(_ prefix: String) { self.prefix = prefix }
    func refs(_ refs: [String]) -> [String] { refs.map { prefix + ":" + $0 } }
    func evidence(_ values: [ResourceReportEvidence]?) -> [ResourceReportEvidence]? {
        values?.map { value in
            var value = value
            value.id = prefix + ":" + value.id
            return value
        }
    }
    func findings(_ values: [ResourceReportFinding]?) -> [ResourceReportFinding]? {
        values?.map { value in
            var value = value
            value.evidenceRefs = refs(value.evidenceRefs)
            return value
        }
    }
    func projects(_ values: [InspectedProject]?) -> [InspectedProject]? {
        values?.map { value in
            var value = value
            value.evidenceRefs = refs(value.evidenceRefs)
            return value
        }
    }
}
