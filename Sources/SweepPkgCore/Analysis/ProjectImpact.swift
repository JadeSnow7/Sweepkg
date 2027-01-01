import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ImpactPackage: Encodable, Sendable {
    public var instanceId: String
    public var environmentId: String
    public var provider: String
    public var name: String
    public var version: String
    public var installPath: String
    public var dependencyPath: [String]
    public var direct: Bool
    public var evidenceRefs: [String]
}
public struct ImpactProject: Encodable, Sendable {
    public var root: String
    public var environmentId: String
    public var requirement: String
    public var dependencyPath: [String]
    public var evidenceRefs: [String]
}
public struct ImpactRequirement: Encodable, Sendable {
    public var project: String
    public var provider: String
    public var name: String
    public var version: String
    public var environmentPath: String?
    public var status: String
    public var installedVersions: [String]
    public var evidenceRefs: [String]
}
public struct ImpactPreview: Encodable, Sendable {
    public var object: String
    public var target = "host"
    public var action: String
    public var executable: String?
    public var arguments: [String]?
    public var parameters: [String: String]
    public var status = "blocked"
    public var reason: String
    public var impacts: [String]
    public var protections: [String]
    public var expectedBenefit: String
    public var recovery: String
    public var verification: [String]
    public var executableAction = false
}
public struct ProjectImpactSummary: Encodable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var dependentCount: Int
    public var affectedProjectCount: Int
    public var processCount: Int
    public var missingCount: Int
    public var versionMismatchCount: Int
    public var targetUnknownCount: Int
    public var uncoveredCount: Int
}
public struct ProjectImpactScope: Encodable, Sendable {
    public var target = "host"
    public var root: String
    public var path: String
    public var inputPath: String
    public var instanceId: String
    public var pids: [Int32]
    public var processVisibility: String
    public var snapshot: String?
    public var manifest: String?
}
public struct ImpactReportGap: Encodable, Sendable {
    public var code: String
    public var subject: String
    public var reason: String
    public var evidenceRefs: [String]
}
public struct ProjectImpactDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "project_impact"
    public var generatedAt = SweepPkgJSON.timestamp()
    public let tool = ToolInfo()
    public var scope: ProjectImpactScope
    public var instanceId: String
    public var coverage: String
    public var gaps: [ImpactReportGap]
    public var summary: ProjectImpactSummary
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public var instance: ImpactPackage?
    public var dependents: [ImpactPackage]?
    public var affectedProjects: [ImpactProject]?
    public var requirements: [ImpactRequirement]?
    public var processes: [ObservedResourceProcess]?
    public var previews: [ImpactPreview]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?
    public func summarized() -> Self {
        var result = self
        result.instance = nil; result.dependents = nil; result.affectedProjects = nil
        result.requirements = nil; result.processes = nil; result.previews = nil
        result.findings = nil; result.evidence = nil
        return result
    }
}

public struct ProjectImpactInspector: Sendable {
    public init() {}
    public func inspect(path: String, root: String? = nil, instanceId: String, snapshot: String? = nil,
                        manifest: String? = nil, pids: [Int32] = []) async throws -> ProjectImpactDocument {
        guard !instanceId.isEmpty, instanceId.utf8.count <= 4096,
              instanceId.rangeOfCharacter(from: .controlCharacters) == nil,
              pids.allSatisfy({ $0 > 0 }) else { throw ProjectInspectionError.invalidScope }
        let inspected = try ProjectInspector().inspect(path: path, root: root)
        let scope = inspected.scope
        let listing = try ProjectInspector().list(root: scope.root)
        var inventory = ImpactInventory(files: .init(root: scope.root), home: ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory())
        inventory.scan(projects: listing.projects ?? [])
        if snapshot == nil {
            // A caller may hold an ID exported by legacy discovery, whose home alias
            // differs from HOME. Match only identities computed from verified paths.
            let normalizers = [PathNormalizer(homeDir: inventory.home), PathNormalizer(homeDir: NSHomeDirectory()), PathNormalizer(homeDir: "")]
            for envIndex in inventory.environments.indices {
                for packageIndex in inventory.environments[envIndex].packages.indices {
                    let original = inventory.environments[envIndex].packages[packageIndex].package
                    guard let installPath = original.installPath else { continue }
                    let inputRoot = URL(fileURLWithPath: root ?? path).standardizedFileURL.path
                    let inputAlias = inputRoot + String(installPath.dropFirst(scope.root.count))
                    let aliases = Set([installPath, URL(fileURLWithPath: installPath).resolvingSymlinksInPath().path, inputAlias])
                        .filter { canonicalPath($0) == installPath }
                    let identities = aliases.flatMap { alias in normalizers.map {
                        PackageIdentity.make(providerID: original.providerID, name: original.name, version: original.version,
                            normalizedPath: $0.normalize(alias), arch: HostInfo.current().arch)
                    } }
                    if let identity = identities.first(where: { $0.canonicalKey == instanceId }) {
                        inventory.environments[envIndex].packages[packageIndex].package = Package(name: original.name,
                            version: original.version, providerID: original.providerID, installPath: installPath,
                            environmentId: original.environmentId, environmentLabel: original.environmentLabel,
                            fingerprint: identity.instanceFingerprint, instanceId: instanceId)
                    }
                }
            }
        }
        var gaps = inspected.gaps + listing.gaps + inventory.gaps
        var evidence = [ResourceReportEvidence]()
        var observedAt: String?
        var inputInvalid = false
        if let snapshot {
            do {
                let document = try JSONDecoder().decode(SnapshotDocument.self, from: ImpactFiles.explicit(snapshot))
                guard document.kind == "snapshot", document.target == nil,
                      document.host.os == HostInfo.current().os, document.host.arch == HostInfo.current().arch,
                      Set(document.scope).count == document.scope.count,
                      Set(document.providers.map(\.id)).count == document.providers.count,
                      Set(document.scope) == Set(document.providers.map(\.id)),
                      ISO8601DateFormatter().date(from: document.generatedAt) != nil else { throw ProjectReadError.unreadable }
                var seen = Set<String>()
                for provider in document.providers {
                    let environments = provider.environments ?? []
                    guard Set(environments.map(\.id)).count == environments.count else { throw ProjectReadError.unreadable }
                    for package in provider.packages {
                        guard let id = package.instanceId, seen.insert(id).inserted else { throw ProjectReadError.unreadable }
                    }
                }
                observedAt = document.generatedAt
                inventory = Self.importSnapshot(document, local: inventory, gaps: &gaps)
                evidence.append(.init(id: "snapshot", basis: "observed", source: URL(fileURLWithPath: snapshot).path,
                    value: "Local snapshot records were checked against in-scope static metadata.", observedAt: document.generatedAt))
            } catch {
                inputInvalid = true
                gaps.append(.init(code: "snapshot_invalid", subject: URL(fileURLWithPath: snapshot).path,
                    reason: "A bounded, unique-key local snapshot with matching host and verifiable installation identities is required. Target snapshots cannot establish local identity."))
                inventory.environments = []
            }
        }
        inventory.environments.sort { ($0.root, $0.provider, $0.id) < ($1.root, $1.provider, $1.id) }
        for index in inventory.environments.indices {
            inventory.environments[index].packages.sort { $0.package.analysisKey < $1.package.analysisKey }
            if inventory.environments[index].provider == "pip", access(inventory.environments[index].executable, X_OK) != 0 {
                gaps.append(.init(code: "environment_executable_unverified", subject: inventory.environments[index].root,
                    reason: "The project-local interpreter is missing or not executable; no native command parameters are offered."))
            }
        }
        let all = inventory.environments.flatMap(\.packages)
        let grouped = Dictionary(grouping: all, by: { $0.package.analysisKey })
        for (key, values) in grouped where values.count > 1 {
            gaps.append(.init(code: "instance_ambiguous", subject: key, reason: "More than one installation has this identity; it cannot be selected safely."))
        }
        let unique = all.filter { grouped[$0.package.analysisKey]?.count == 1 }
        let results = Self.results(inventory.environments, allowed: Set(unique.map { $0.package.analysisKey }))
        let metadata = DependencyCollectionResult(byInstanceId: unique.reduce(into: [:]) { $0[$1.package.analysisKey] = .init(directDependencies: $1.dependencies) })
        let graph = DependencyGraph(results: results, metadata: metadata)
        for package in unique {
            let id = "pkg-\(evidence.count + 1)"
            evidence.append(.init(id: id, basis: "observed", source: package.source, value: package.package.analysisKey))
            for _ in graph.unresolvedDependencies(of: package.package.analysisKey) {
                gaps.append(.init(code: "dependency_missing", subject: package.source, reason: "An installed package declares a dependency not verified in the same environment."))
            }
        }
        func refs(_ id: String) -> [String] { evidence.filter { $0.value == id || (observedAt != nil && $0.id == "snapshot") }.map(\.id) }
        let selected = unique.first { $0.package.analysisKey == instanceId }
        if selected == nil {
            gaps.append(.init(code: "instance_not_verified", subject: "requested_instance", reason: "The requested instance was not uniquely verified in this local scope. Provide an in-scope local snapshot or inspect the static environment metadata."))
        }
        func packageResult(_ installed: ImpactInstalled, chain: [String], direct: Bool) -> ImpactPackage {
            let package = installed.package
            return .init(instanceId: package.analysisKey, environmentId: package.environmentId!, provider: package.providerID,
                name: package.name, version: package.version, installPath: package.installPath!, dependencyPath: chain,
                direct: direct, evidenceRefs: Array(Set(chain.flatMap(refs))).sorted())
        }
        var dependents = [ImpactPackage]()
        if selected != nil {
            let direct = Set(graph.directDependents(of: instanceId).map(\.id))
            for node in graph.transitiveDependents(of: instanceId) {
                if let installed = unique.first(where: { $0.package.analysisKey == node.id }) {
                    dependents.append(packageResult(installed, chain: Self.chain(from: node.id, to: instanceId, graph: graph), direct: direct.contains(node.id)))
                }
            }
        }
        var requirements = Self.projectRequirements(projects: listing.projects ?? [], inventory: inventory, gaps: &gaps, evidence: &evidence)
        if let manifest {
            do {
                let data = try ImpactFiles.explicit(manifest)
                let document = try JSONDecoder().decode(ManifestDocument.self, from: data)
                guard document.kind == "manifest", (1...SweepPkgSchema.currentVersion).contains(document.schemaVersion) else { throw ProjectReadError.unreadable }
                if document.environments.contains(where: { Self.scopedEnvironment($0.path, root: scope.root) == nil }) {
                    gaps.append(.init(code: "manifest_environments_uncovered", subject: URL(fileURLWithPath: manifest).path,
                        reason: "Manifest environment declarations outside the requested scope were not inspected."))
                }
                for item in document.packages {
                    guard ImpactInventory.name(item.name, provider: item.provider), ImpactInventory.version(item.version),
                          ["pip", "npm", "cargo", "gem", "uv_tool", "homebrew_formula", "homebrew_cask"].contains(item.provider) else { throw ProjectReadError.unreadable }
                    let reference = "manifest-\(evidence.count + 1)"
                    evidence.append(.init(id: reference, basis: "declared", source: URL(fileURLWithPath: manifest).path, value: item.name + "==" + item.version))
                    guard ["pip", "npm"].contains(item.provider) else {
                        gaps.append(.init(code: "manifest_provider_uncovered", subject: URL(fileURLWithPath: manifest).path,
                            reason: "A valid manifest provider is outside the supported static project-local checks."))
                        requirements.append(.init(project: inspected.projects?.first?.root ?? scope.path, provider: item.provider,
                            name: item.name, version: item.version, environmentPath: nil, status: "uncovered", installedVersions: [], evidenceRefs: [reference]))
                        continue
                    }
                    guard let path = item.environmentPath, let env = Self.manifestEnvironment(path, provider: item.provider, inventory: inventory) else {
                        gaps.append(.init(code: "manifest_target_unknown", subject: URL(fileURLWithPath: manifest).path,
                            reason: "A manifest requirement has no unique in-scope project environment. Global installation cannot substitute for a local requirement."))
                        requirements.append(.init(project: inspected.projects?.first?.root ?? scope.path, provider: item.provider,
                            name: item.name, version: item.version, environmentPath: nil, status: "target_unknown", installedVersions: [], evidenceRefs: [reference]))
                        continue
                    }
                    for project in env.projects {
                        requirements.append(.init(project: project, provider: item.provider, name: item.name, version: item.version,
                            environmentPath: env.root, status: "unchecked", installedVersions: [], evidenceRefs: [reference]))
                    }
                }
            } catch {
                gaps.append(.init(code: "manifest_invalid", subject: URL(fileURLWithPath: manifest).path,
                    reason: "The migration manifest must be bounded, valid, use unique JSON keys and identify only environments inside the requested root."))
            }
        }
        // Merge repeated declarations while retaining every independent source.
        var merged = [String: ImpactRequirement]()
        for requirement in requirements {
            let key = [requirement.project, requirement.provider, requirement.environmentPath ?? "", requirement.name, requirement.version].joined(separator: "\0")
            if var prior = merged[key] { prior.evidenceRefs += requirement.evidenceRefs; merged[key] = prior }
            else { merged[key] = requirement }
        }
        requirements = merged.values.sorted { ($0.project, $0.provider, $0.name, $0.version) < ($1.project, $1.provider, $1.name, $1.version) }
        let selectedRoot = inspected.projects?.first?.root ?? scope.path
        let relevantRoots = Set(inventory.environments.filter { $0.id == selected?.package.environmentId }.flatMap(\.projects)).union([selectedRoot])
        requirements = requirements.filter { relevantRoots.contains($0.project) }
        var previews = [ImpactPreview]()
        for index in requirements.indices {
            let requirement = requirements[index]
            if requirement.status == "uncovered" { continue }
            guard let env = inventory.environments.first(where: { $0.root == requirement.environmentPath && $0.provider == requirement.provider }) else {
                requirements[index].status = "target_unknown"
                gaps.append(.init(code: "requirement_target_unknown", subject: requirement.project,
                    reason: "No verified local environment satisfies the project's target. A same-name global installation is insufficient.")); continue
            }
            let candidates = env.packages.filter { Self.sameName($0.package.name, requirement.name, provider: env.provider) }
            requirements[index].installedVersions = Array(Set(candidates.map { $0.package.version })).sorted()
            // Use the existing checker only with validated, local environment paths and unique provider scans.
            let document = ManifestDocument(selectionMode: .explicit, environments: [], packages: [
                .init(provider: requirement.provider, name: requirement.name, version: requirement.version,
                      environmentPath: env.root, environmentLabel: nil)
            ], warnings: [])
            let check = env.provider == "pip" ? try await ManifestPlanner.check(document, file: requirement.project, results: results, pinVersions: true, homeDir: inventory.home) : nil
            let versions = requirements[index].installedVersions
            let status = versions.contains(requirement.version) ? "satisfied" : versions.isEmpty ? "missing" : "version_mismatch"
            requirements[index].status = !env.complete && status != "satisfied" ? "uncovered" : status
            if requirements[index].status != "satisfied" {
                let action = status == "version_mismatch" ? "review_version" : "install"
                let step = check?.plan.steps.first
                let usable = env.complete && env.provider == "pip" && access(env.executable, X_OK) == 0 && step?.executable == env.executable && step?.arguments != nil && requirements[index].status != "uncovered"
                previews.append(.init(object: requirement.name, action: action,
                    executable: usable ? step?.executable : nil, arguments: usable ? step?.arguments : nil,
                    parameters: ["project": requirement.project, "environmentPath": env.root, "version": requirement.version],
                    reason: status == "version_mismatch" ? "Version differs; no upgrade was requested or planned." : env.provider == "npm" ? "Native npm preview installs globally; it cannot repair a project-local dependency." : "Read-only proposal. Coverage, authorization and target identity must be rechecked before any action.",
                    impacts: [requirement.project], protections: ["Preserve sibling environments and existing versions; no implicit upgrade."],
                    expectedBenefit: "Restore the declared requirement in its project environment.",
                    recovery: "An install can change dependencies; capture exact prior versions before an authorized repair. Exact restoration is not established.",
                    verification: ["Recheck the exact requirement inside this environment.", "Run separately authorized project validation."]))
            }
        }
        var affected = [ImpactProject]()
        for requirement in requirements where requirement.status == "satisfied" {
            guard let env = inventory.environments.first(where: { $0.root == requirement.environmentPath && $0.provider == requirement.provider }),
                  let installed = env.packages.first(where: { Self.sameName($0.package.name, requirement.name, provider: env.provider) && $0.package.version == requirement.version }) else { continue }
            let chain = Self.chain(from: installed.package.analysisKey, to: instanceId, graph: graph)
            if !chain.isEmpty {
                affected.append(.init(root: requirement.project, environmentId: env.id, requirement: requirement.name,
                    dependencyPath: chain, evidenceRefs: Array(Set(requirement.evidenceRefs + chain.flatMap(refs))).sorted()))
            }
        }
        var processes = [ObservedResourceProcess]()
        if pids.isEmpty {
            gaps.append(.init(code: "processes_not_observed", subject: scope.root, reason: "No explicit PID was requested; process usage was not observed."))
        } else if let selected {
            if selected.resources.isEmpty {
                gaps.append(.init(code: "package_resources_unknown", subject: selected.source, reason: "No bounded package file ownership was verified; shared interpreters and site-packages directories cannot prove package use."))
            } else {
                let activity = try await SystemResourceInspector().activity(root: scope.root, pids: pids, resourceRoots: selected.resources)
                gaps += activity.gaps
                let prefix = "process-"
                for item in activity.evidence ?? [] {
                    var item = item; item.id = prefix + item.id; evidence.append(item)
                }
                let ownedResources = Set(selected.resources)
                processes = (activity.processes ?? []).filter { !ownedResources.isDisjoint(with: $0.resourceReferences) }.map { item in
                    var item = item
                    item.resourceReferences = item.resourceReferences.filter(ownedResources.contains)
                    item.evidenceRefs = item.evidenceRefs.map { prefix + $0 }
                    return item
                }
                let retainedRefs = Set(processes.flatMap(\.evidenceRefs))
                evidence.removeAll { $0.id.hasPrefix(prefix) && !retainedRefs.contains($0.id) }
                for process in processes {
                    previews.append(.init(object: "pid:\(process.pid)", action: "stop_service", parameters: ["pid": String(process.pid), "startedAt": process.startedAt],
                        reason: "Observed package use does not establish service ownership or permission to stop it.", impacts: process.projects,
                        protections: ["Preserve all current process users and in-flight work."], expectedBenefit: "Release resources only after service use and restart requirements are confirmed.",
                        recovery: "A verified restart command and recoverability of in-flight state are unknown.",
                        verification: ["Recheck PID start identity, listeners, users and restart procedure before any authorized action."]))
                }
            }
        }
        gaps.append(.init(code: "outside_scope_unknown", subject: scope.root, reason: "Projects and processes outside this requested scope remain unknown. No safe-removal or unused claim can be made."))
        if let selected {
            let native = PackageOperator(results: results, metadata: metadata)
            let plan = try await native.plan(.uninstall, name: selected.package.name, provider: selected.package.providerID,
                env: selected.package.environmentId, instanceId: instanceId)
            let step = plan.steps.first
            let env = inventory.environments.first { $0.id == selected.package.environmentId }
            let usable = selected.package.providerID == "pip" && env.map { $0.complete && access($0.executable, X_OK) == 0 } == true
            previews.insert(.init(object: instanceId, action: "uninstall", executable: usable ? step?.executable : nil,
                arguments: usable ? step?.arguments : nil, parameters: ["instanceId": instanceId, "environmentId": selected.package.environmentId!],
                reason: "Use and coverage are incomplete; removal is not approved.", impacts: affected.map(\.root).sorted(),
                protections: ["Preserve dependent packages, associated projects, running users and out-of-scope installations."],
                expectedBenefit: "Potential environment simplification; no disk benefit was measured.",
                recovery: "Reinstalling this version does not establish exact restoration of files or dependent state.",
                verification: ["Recheck exact instance identity and all dependency paths.", "Complete usage coverage and establish recovery before any authorized action."]), at: 0)
        }
        // One environment repair is one proposal, even when several projects declare it.
        var groupedPreviews = [String: ImpactPreview]()
        var previewOrder = [String]()
        for var preview in previews {
            preview.parameters.removeValue(forKey: "project")
            let key = [preview.action, preview.object, preview.parameters["environmentPath"] ?? preview.parameters["environmentId"] ?? "", preview.parameters["version"] ?? ""].joined(separator: "\0")
            if var prior = groupedPreviews[key] {
                prior.impacts = Array(Set(prior.impacts + preview.impacts)).sorted()
                groupedPreviews[key] = prior
            } else { groupedPreviews[key] = preview; previewOrder.append(key) }
        }
        previews = previewOrder.map { groupedPreviews[$0]! }
        var findings = requirements.filter { $0.status != "satisfied" }.map { item in
            ResourceReportFinding(code: "project_dependency_" + item.status, severity: item.status == "missing" || item.status == "version_mismatch" ? "blocker" : "warning",
                subject: item.project, message: "Project-local requirement \(item.name) is \(item.status).", evidenceRefs: item.evidenceRefs,
                suggestedAction: item.status == "version_mismatch" ? "review_project_version" : "review_project_environment")
        }
        findings.sort { ($0.severity == "blocker" ? 0 : 1, $0.subject, $0.code, $0.message) < ($1.severity == "blocker" ? 0 : 1, $1.subject, $1.code, $1.message) }
        var seenGaps = Set<String>()
        gaps = gaps.filter { seenGaps.insert([$0.subject, $0.code, $0.reason].joined(separator: "\0")).inserted }
        gaps.sort { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        affected.sort { ($0.root, $0.requirement) < ($1.root, $1.requirement) }
        requirements.sort { ($0.project, $0.provider, $0.name, $0.version) < ($1.project, $1.provider, $1.name, $1.version) }
        var query = ["sweep-pkg", "project", "impact", scope.path, "--root", scope.root, "--instance", instanceId]
        if let snapshot { query += ["--snapshot", URL(fileURLWithPath: snapshot).path] }
        if let manifest { query += ["--manifest", URL(fileURLWithPath: manifest).path] }
        for pid in Set(pids).sorted() { query += ["--pid", String(pid)] }; query += ["--json"]
        let impactScope = ProjectImpactScope(root: scope.root, path: scope.path, inputPath: scope.inputPath,
            instanceId: instanceId, pids: Set(pids).sorted(), processVisibility: pids.isEmpty ? "not_requested" : "explicit_pids",
            snapshot: snapshot.map { URL(fileURLWithPath: $0).path }, manifest: manifest.map { URL(fileURLWithPath: $0).path })
        let reportGaps = gaps.map { gap in
            ImpactReportGap(code: gap.code, subject: gap.subject, reason: gap.reason,
                evidenceRefs: Array(Set(evidence.filter {
                    $0.source == gap.subject || URL(fileURLWithPath: $0.source).deletingLastPathComponent().path == gap.subject
                }.map(\.id))).sorted())
        }
        let coverage: String = selected == nil || inputInvalid || inspected.coverage == "unavailable" ? "unavailable" : "partial"
        let blockers: [ResourceReportFinding] = findings.filter { $0.severity == "blocker" }
        let affectedProjectCount: Int = Set(affected.map(\.root)).count
        let missingCount: Int = requirements.filter { $0.status == "missing" || $0.status == "missing_environment" }.count
        let versionMismatchCount: Int = requirements.filter { $0.status == "version_mismatch" }.count
        let targetUnknownCount: Int = requirements.filter { $0.status == "target_unknown" }.count
        let uncoveredCount: Int = requirements.filter { $0.status == "uncovered" }.count
        let summary: ProjectImpactSummary = ProjectImpactSummary(
            issueCount: findings.count, blockerCount: blockers.count, gapCount: gaps.count,
            dependentCount: dependents.count, affectedProjectCount: affectedProjectCount, processCount: processes.count,
            missingCount: missingCount, versionMismatchCount: versionMismatchCount,
            targetUnknownCount: targetUnknownCount, uncoveredCount: uncoveredCount)
        let blockerCodes: [String] = Array(Set(blockers.map(\.code))).sorted()
        let instance: ImpactPackage? = selected.map { packageResult($0, chain: [instanceId], direct: false) }
        return ProjectImpactDocument(scope: impactScope, instanceId: instanceId, coverage: coverage, gaps: reportGaps,
            summary: summary, blockerCodes: blockerCodes, nextQuery: query, instance: instance, dependents: dependents,
            affectedProjects: affected, requirements: requirements, processes: processes, previews: previews, findings: findings, evidence: evidence)
    }

    private static func scopedEnvironment(_ path: String, root: String) -> String? {
        let expanded = PathNormalizer().expandManifestPath(path)
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0), let canonical = canonicalPath(expanded), containsPath(root, canonical) else { return nil }
        return canonical
    }
    private static func manifestEnvironment(_ path: String, provider: String, inventory: ImpactInventory) -> ImpactEnvironment? {
        let expanded = PathNormalizer(homeDir: inventory.home).expandManifestPath(path)
        guard expanded.hasPrefix("/"), !expanded.utf8.contains(0) else { return nil }
        let entry = entryPath(expanded)
        guard containsPath(inventory.files.root, entry) else { return nil }
        let directory = canonicalPath(expanded)
        let matches = inventory.environments.filter {
            $0.provider == provider && ($0.root == directory || (provider == "pip" && entryPath($0.executable) == entry))
        }
        return matches.count == 1 ? matches[0] : nil
    }
    private static func sameName(_ lhs: String, _ rhs: String, provider: String) -> Bool {
        provider == "pip" ? PackageNameNormalizer.pep503(lhs) == PackageNameNormalizer.pep503(rhs) : lhs == rhs
    }
    private static func chain(from: String, to: String, graph: DependencyGraph) -> [String] {
        guard graph.node(id: from) != nil, graph.node(id: to) != nil else { return [] }
        var queue = [[from]]
        var seen: Set<String> = [from]
        var cursor = 0
        while cursor < queue.count {
            let path = queue[cursor]; cursor += 1
            if path.last == to { return path }
            for child in graph.directDependencies(of: path.last!) where seen.insert(child.id).inserted { queue.append(path + [child.id]) }
        }
        return []
    }
    private static func results(_ environments: [ImpactEnvironment], allowed: Set<String>) -> [PackageScanResult] {
        Dictionary(grouping: environments, by: \.provider).sorted { $0.key < $1.key }.map { provider, environments in
            let records = environments.map { env in
                EnvironmentScanResult(id: env.id, label: env.root, kind: provider == "pip" ? .venv : .custom,
                    executablePath: env.executable, rootPath: env.root, status: .ok,
                    packages: env.packages.map(\.package).filter { allowed.contains($0.analysisKey) }, isComplete: env.complete)
            }
            return PackageScanResult(providerID: provider, displayName: provider, status: .ok,
                packages: records.flatMap(\.packages), isComplete: environments.allSatisfy(\.complete), environments: records)
        }
    }
    private static func importSnapshot(_ document: SnapshotDocument, local: ImpactInventory, gaps: inout [ResourceReportGap]) -> ImpactInventory {
        var result = local
        result.environments = []
        let normalizers = [PathNormalizer(homeDir: local.home), PathNormalizer(homeDir: NSHomeDirectory()), PathNormalizer(homeDir: "")]
        for provider in document.providers {
            guard ["pip", "npm"].contains(provider.id) else {
                gaps.append(.init(code: "snapshot_provider_uncovered", subject: "snapshot", reason: "An imported provider is not covered by static project-local verification.")); continue
            }
            if provider.status != .ok || !provider.complete {
                gaps.append(.init(code: "snapshot_scan_incomplete", subject: provider.id, reason: "The imported provider scan failed or was incomplete; absence does not prove a missing installation."))
            }
            for record in provider.environments ?? [] {
                guard let rawRoot = record.rootPath, rawRoot.hasPrefix("/"), let root = scopedEnvironment(rawRoot, root: local.files.root),
                      var env = local.environments.first(where: { $0.root == root && $0.provider == provider.id }) else {
                    gaps.append(.init(code: "snapshot_environment_unverified", subject: provider.id, reason: "An imported environment cannot be verified inside the requested project scope.")); continue
                }
                let sourcePackages = env.packages
                let expectedIDs = normalizers.map { EnvironmentID.make(kind: record.kind, normalizedRootPath: $0.normalize(rawRoot), arch: document.host.arch) }
                if (provider.id == "pip" && record.kind != .venv) || (!expectedIDs.contains(record.id) && record.id != env.id) {
                    env.complete = false
                    gaps.append(.init(code: "snapshot_environment_identity_mismatch", subject: root, reason: "Imported environment identity does not match its local root and kind."))
                } else { env.id = record.id }
                env.complete = env.complete && provider.complete && provider.status == .ok && record.complete && record.status == .ok
                if record.status != .ok || !record.complete {
                    gaps.append(.init(code: "snapshot_environment_incomplete", subject: root, reason: "The imported environment was not completely scanned."))
                }
                // The imported executable is never trusted. A native preview uses the local, bounded executable only.
                env.packages = sourcePackages.map { item in
                    var item = item
                    let package = item.package
                    item.package = Package(name: package.name, version: package.version, providerID: package.providerID,
                        installPath: package.installPath, environmentId: env.id, environmentLabel: root,
                        fingerprint: package.fingerprint, instanceId: package.instanceId)
                    return item
                }
                let recorded = provider.packages.filter { $0.environmentId == record.id }
                if sourcePackages.contains(where: { localPackage in !recorded.contains(where: { sameName($0.name, localPackage.package.name, provider: provider.id) && $0.version == localPackage.package.version }) }) {
                    env.complete = false
                    gaps.append(.init(code: "snapshot_inventory_differs", subject: root, reason: "Current local installations are absent from the imported inventory; they are retained as current facts, not treated as missing."))
                }
                for package in provider.packages where package.environmentId == record.id {
                    guard ImpactInventory.name(package.name, provider: provider.id), ImpactInventory.version(package.version),
                          let rawPath = package.installPath, rawPath.hasPrefix("/"),
                          let path = canonicalPath(rawPath), containsPath(root, path),
                          let id = package.instanceId,
                          // Old discovery normalizes against NSHomeDirectory, while export uses HOME.
                          // Preserve either original identity only after its actual in-scope path is verified.
                          normalizers.contains(where: {
                              let identity = PackageIdentity.make(providerID: provider.id, name: package.name, version: package.version,
                                  normalizedPath: $0.normalize(rawPath), arch: document.host.arch)
                              return identity.canonicalKey == id && identity.instanceFingerprint == package.fingerprint
                          }),
                          let verified = sourcePackages.first(where: {
                              sameName($0.package.name, package.name, provider: provider.id) && $0.package.version == package.version && $0.package.installPath == path
                          }) else {
                        env.complete = false
                        gaps.append(.init(code: "snapshot_package_unverified", subject: root, reason: "An imported package identity, path or version does not match verified local metadata.")); continue
                    }
                    if package.dependencies == nil {
                        env.complete = false
                        gaps.append(.init(code: "snapshot_dependencies_missing", subject: verified.source, reason: "The imported record has no dependency coverage; current static declarations are retained."))
                    }
                    if let dependencies = package.dependencies,
                       !dependencies.allSatisfy({ ImpactInventory.name($0, provider: provider.id) }) || Set(dependencies.map { provider.id == "pip" ? PackageNameNormalizer.pep503($0) : $0 }) != Set(verified.dependencies.map { provider.id == "pip" ? PackageNameNormalizer.pep503($0) : $0 }) {
                        env.complete = false
                        gaps.append(.init(code: "snapshot_dependencies_differ", subject: verified.source, reason: "Imported dependency declarations differ from current static metadata; current metadata is shown."))
                    }
                    let original = Package(name: package.name, version: package.version, providerID: provider.id,
                        installPath: path, environmentId: env.id, environmentLabel: root, fingerprint: package.fingerprint, instanceId: id)
                    if let index = env.packages.firstIndex(where: { sameName($0.package.name, original.name, provider: provider.id) && $0.package.version == original.version }) {
                        env.packages[index] = .init(package: original, dependencies: verified.dependencies, resources: verified.resources, source: verified.source)
                    }
                }
                result.environments.append(env)
            }
            let known = Set((provider.environments ?? []).map(\.id))
            if provider.packages.contains(where: { $0.environmentId.map(known.contains) != true }) {
                gaps.append(.init(code: "snapshot_environment_unknown", subject: provider.id, reason: "An imported package refers to an unknown environment and was excluded."))
            }
        }
        return result
    }
    private static func projectRequirements(projects: [InspectedProject], inventory: ImpactInventory,
                                            gaps: inout [ResourceReportGap], evidence: inout [ResourceReportEvidence]) -> [ImpactRequirement] {
        var output = [ImpactRequirement]()
        for project in projects {
            for provider in ["pip", "npm"] {
                let file = project.root + (provider == "pip" ? "/requirements.txt" : "/package.json")
                guard FileManager.default.fileExists(atPath: file) else {
                    if provider == "pip", project.ecosystems.contains("python") {
                        gaps.append(.init(code: "project_requirements_unverified", subject: project.root, reason: "No supported exact requirements.txt was found; dynamic or other Python declarations remain unverified."))
                    }
                    continue
                }
                do {
                    let data = try inventory.files.read(file)
                    var requirements = [(String, String)]()
                    if provider == "pip" {
                        guard let text = String(data: data, encoding: .utf8) else { throw ProjectReadError.unreadable }
                        for raw in text.split(separator: "\n") {
                            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if line.isEmpty || line.hasPrefix("#") { continue }
                            let pair = line.components(separatedBy: "==")
                            guard pair.count == 2, ImpactInventory.name(pair[0]), ImpactInventory.version(pair[1]) else {
                                gaps.append(.init(code: "project_requirement_unverified", subject: file, reason: "Only exact, static package requirements can be compared; unsupported declarations were not evaluated.")); continue
                            }
                            requirements.append((pair[0], pair[1]))
                        }
                    } else {
                        try StrictJSON.validateTokens(in: data)
                        try ImpactFiles.uniqueJSONKeys(data)
                        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProjectReadError.unreadable }
                        for key in ["dependencies", "devDependencies"] {
                            guard let value = fields[key] else { continue }
                            guard let dependencies = value as? [String: Any] else { throw ProjectReadError.unreadable }
                            for (name, value) in dependencies.sorted(by: { $0.key < $1.key }) {
                                guard ImpactInventory.name(name, provider: "npm"), let version = value as? String,
                                      version.wholeMatch(of: /[0-9]+(?:\.[0-9]+){1,2}(?:-[A-Za-z0-9.]+)?/) != nil else {
                                    gaps.append(.init(code: "project_requirement_unverified", subject: file, reason: "A Node requirement is not an exact supported version and remains unverified.")); continue
                                }
                                requirements.append((name, version))
                            }
                        }
                    }
                    let env = inventory.environments.first { $0.projects.contains(project.root) && $0.provider == provider }
                    for (name, version) in requirements {
                        let id = "declaration-\(evidence.count + 1)"
                        evidence.append(.init(id: id, basis: "declared", source: file, value: name + "==" + version))
                        output.append(.init(project: project.root, provider: provider, name: name, version: version,
                            environmentPath: env?.root, status: "unchecked", installedVersions: [], evidenceRefs: [id]))
                    }
                } catch {
                    gaps.append(.init(code: "project_requirements_read_failed", subject: file, reason: "Project requirements could not be read as bounded static data."))
                }
            }
        }
        return output
    }
}
