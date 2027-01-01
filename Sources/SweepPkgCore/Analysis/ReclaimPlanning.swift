import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ReclaimPlanScope: Encodable, Sendable {
    public var target = "host"
    public var roots: [String]
    public var volumePath: String
    public var protect: [String]
    public var preserveRecentDays: Int?
    public var pids: [Int32]?
    public var visibility: String
}

public struct ReclaimPlanVolume: Encodable, Sendable, Equatable {
    public var device: UInt64
    public var mountPoint: String?
}

public struct ReclaimPlanItem: Encodable, Sendable, Identifiable {
    public let resourceID: String
    public var id: String
    public var path: String
    public var target = "host"
    public var grade: String
    public var rebuildCost: String
    public var volume: ReclaimPlanVolume
    public var reasonCodes: [String]
    public var reasons: [String]
    public var evidenceRefs: [String]
    public var action = "preview_remove_exact_directory"
    public var parameters: [String]
    public var impact: String
    public var protectionScope: [String]
    public var recovery: String
    public var verification: [String]
    public var spaceAccounting: SelectedSpaceAccounting?
}

public struct ReclaimPlan: Encodable, Sendable {
    public var id: String
    public var selected: [ReclaimPlanItem]?
    public var excluded: [ReclaimPlanItem]?
    public var volume: ReclaimPlanVolume
    public var goalBytes: Int64
    public var spaceAccounting: SelectedSpaceAccounting
    public var rebuildCost: [String]
    public var goalStatus: String
    public var shortfallBytes: Int64?
    public var reasons: [String]
    public var selectedCount: Int
    public var excludedCount: Int
}

public struct ReclaimPlanSummary: Encodable, Sendable {
    public var issueCount: Int
    public var blockerCount: Int
    public var gapCount: Int
    public var candidateCount: Int
    public var planCount: Int
}

public struct ReclaimPlanDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim_plan"
    public var generatedAt: String
    public let tool = ToolInfo()
    public var scope: ReclaimPlanScope
    public var coverage: String
    public var gaps: [ResourceReportGap]
    public var summary: ReclaimPlanSummary
    public var blockerCodes: [String]
    public var nextQuery: [String]
    public let executionAllowed = false
    /// Absent if any required evidence is missing. Equality says only that the observed facts match.
    public let observationID: String?
    public var plans: [ReclaimPlan]
    public var volumeDiagnostics: [VolumeDiagnostic]?
    public var findings: [ResourceReportFinding]?
    public var evidence: [ResourceReportEvidence]?

    public func summarized() -> Self {
        var result = self
        result.findings = nil
        result.volumeDiagnostics = nil
        result.evidence = nil
        for index in result.plans.indices { result.plans[index].selected = nil; result.plans[index].excluded = nil }
        return result
    }
}

struct ReclaimPlanActivity: Sendable {
    var paths: [String]
    var gaps: [ResourceReportGap]

    static func collect(pids requested: [Int32]?) -> Self {
        var result = Self(paths: [], gaps: [])
        let pids: [Int32]
        do { pids = try requested ?? NativeResourceProbe.pids() }
        catch {
            return .init(paths: [], gaps: [.init(code: "process_list_unavailable", subject: "host", reason: "Active resource use could not be checked.")])
        }
        for pid in pids {
            if Task.isCancelled { break }
            guard let before = NativeResourceProbe.identity(pid) else {
                result.gaps.append(.init(code: "process_identity_unavailable", subject: String(pid), reason: "Requested process identity could not be verified."))
                continue
            }
            let raw = NativeResourceProbe.read(pid, includeMetrics: false, includePaths: true)
            guard NativeResourceProbe.identity(pid) == before else {
                result.gaps.append(.init(code: "process_changed", subject: String(pid), reason: "Process identity changed during activity collection."))
                continue
            }
            result.gaps += raw.gaps.filter { ["cwd_unavailable", "executable_unavailable", "startup_paths_unavailable", "open_files_unavailable", "open_file_unavailable"].contains($0.code) }
            var clues = raw.files + [raw.cwd, raw.executable].compactMap { $0 }
            // Reuse runtime entry-script parsing: the script may be closed but still present in argv.
            clues += ProcessStartupPaths.paths(arguments: raw.arguments, executable: raw.executable, cwd: raw.cwd)
            result.paths += clues.compactMap(SystemResourceInspector.verifiedPath)
        }
        result.paths = Array(Set(result.paths)).sorted()
        return result
    }
}

public struct ReclaimPlanner: Sendable {
    private let volumeCollector: VolumeDiagnosticsCollector
    private let metadataOnly: Bool
    private let activity: @Sendable ([Int32]?) -> ReclaimPlanActivity
    private let allocation: @Sendable (String, FileAllocationEvidence) -> FileAllocationEvidence
    private let now: @Sendable () -> Date

    /// No process evidence is available in this scope. The usual safety rules exclude
    /// candidates with unknown activity and prevent issuance of a complete observation ID.
    public static let localMetadata = Self(volumeCollector: .localMetadata, activity: { _ in
        .init(paths: [], gaps: [.init(code: "activity_not_queried", subject: "scope",
                                      reason: "Local metadata mode does not inspect running processes.")])
    }, metadataOnly: true)

    public init(volumeCollector: VolumeDiagnosticsCollector = .system) {
        self.init(volumeCollector: volumeCollector, activity: ReclaimPlanActivity.collect,
                  allocation: { _, evidence in evidence }, now: { Date() })
    }

    init(volumeCollector: VolumeDiagnosticsCollector, activity: @escaping @Sendable ([Int32]?) -> ReclaimPlanActivity,
         allocation: @escaping @Sendable (String, FileAllocationEvidence) -> FileAllocationEvidence = { _, evidence in evidence },
         now: @escaping @Sendable () -> Date = { Date() }, metadataOnly: Bool = false) {
        self.metadataOnly = metadataOnly
        self.volumeCollector = volumeCollector
        self.activity = activity
        self.allocation = allocation
        self.now = now
    }

    public func plan(roots inputs: [String], volume inputVolume: String, goalBytes: Int64, protect: [String] = [],
                     preserveRecentDays: Int? = nil, pids: [Int32]? = nil) throws -> ReclaimPlanDocument {
        guard !inputs.isEmpty, goalBytes > 0, preserveRecentDays.map({ $0 >= 0 }) != false,
              (!metadataOnly || pids == nil), pids?.isEmpty != true, pids?.allSatisfy({ $0 > 0 }) != false,
              (inputs + [inputVolume] + protect).allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else { throw ProjectInspectionError.invalidScope }
        try Task.checkCancellation()
        let generated = now()
        let resolvedRoots = inputs.compactMap(canonicalPath)
        let roots = Array(Set(inputs.map { canonicalPath($0) ?? URL(fileURLWithPath: $0).path })).sorted()
        let resolvedVolume = canonicalPath(inputVolume)
        let volumePath = resolvedVolume ?? URL(fileURLWithPath: inputVolume).path
        let requestedPIDs: [Int32]? = metadataOnly ? [] : pids.map { Array(Set($0)).sorted() }
        var gaps = inputs.filter { canonicalPath($0) == nil }.map {
            ResourceReportGap(code: "path_unavailable", subject: $0, reason: "The explicit scan root could not be resolved; it was not normalized into another directory.")
        }
        var entries = [String: ProjectSpaceEntry]()
        var projects = [String: InspectedProject]()
        var availableRoots = 0
        let rootDevices = Dictionary(uniqueKeysWithValues: Set(resolvedRoots).compactMap { root in fileInfo(root).map { (root, $0.st_dev) } })
        for root in Set(resolvedRoots).sorted() where !resolvedRoots.contains(where: {
            $0 != root && containsPath($0, root) && rootDevices[$0] == rootDevices[root]
        }) {
            try Task.checkCancellation()
            let report = try ProjectInspector().inspect(path: root, root: root)
            if report.coverage == "unavailable" { gaps += report.gaps; continue }
            availableRoots += 1
            let scan = ProjectSpaceInspector.scan(root: root, boundary: root, initial: report)
            try Task.checkCancellation()
            gaps += scan.gaps
            for var entry in scan.entries {
                entry.allocation = allocation(entry.path, entry.allocation)
                entries[entry.path] = entry
            }
            for project in scan.projects { projects[project.root] = project }
        }
        let targetInfo = resolvedVolume.flatMap(fileInfo)
        if targetInfo == nil { gaps.append(.init(code: "volume_unavailable", subject: volumePath, reason: "The target volume path does not exist or cannot be inspected.")) }
        try Task.checkCancellation()
        let active = availableRoots > 0 && targetInfo != nil ? activity(requestedPIDs) : .init(paths: [], gaps: [])
        try Task.checkCancellation()
        gaps += active.gaps
        let all = entries.values.sorted { $0.path < $1.path }
        let childrenByParent = Dictionary(grouping: all) { ($0.path as NSString).deletingLastPathComponent }
        var protectedPaths = [String]()
        var protections: [(String, stat)] = []
        var protectedIDs = Set<FileIdentity>()
        var protectionUnknown = false
        for input in protect.sorted() {
            guard let path = canonicalPath(input), let info = fileInfo(path) else {
                protectionUnknown = true
                gaps.append(.init(code: "protection_unresolved", subject: input, reason: "The protected target cannot be verified; all removal previews are blocked."))
                continue
            }
            protectedPaths.append(path)
            protections.append((path, info))
            protectedIDs.insert(FileIdentity(info))
            if info.st_mode & S_IFMT == S_IFDIR {
                // Reuse only the bounded scan. A protection request does not authorize a second tree scan.
                let descendants = all.filter { containsPath(path, $0.path) }
                if !resolvedRoots.contains(where: { containsPath($0, path) }) || descendants.isEmpty ||
                    gaps.contains(where: { containsPath(path, $0.subject) }) {
                    protectionUnknown = true
                }
                for entry in descendants {
                    protectedIDs.insert(entry.identity)
                    if entry.info.st_mode & S_IFMT == S_IFLNK { protectionUnknown = true }
                }
            }
        }
        if protectionUnknown && !gaps.contains(where: { $0.code == "protection_unresolved" }) {
            gaps.append(.init(code: "protection_unresolved", subject: "protect", reason: "Protected descendants could not be fully verified; removal previews are blocked."))
        }
        let anchors = Set(roots + Array(projects.keys))
        var candidates = [String: (cost: Int, source: String)]()
        for anchor in anchors.sorted() {
            for rule in CacheCatalog(homeDirectory: anchor, platform: .current).rules where (entries[rule.path]?.info.st_mode ?? 0) & S_IFMT == S_IFDIR {
                if rule.category == .packageCache { candidates[rule.path] = (1, "known_cache") }
                else { candidates[rule.path] = (3, "persistent_or_update_data") }
            }
        }
        for entry in all where entry.info.st_mode & S_IFMT == S_IFDIR {
            let name = (entry.path as NSString).lastPathComponent
            if ["__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".vite"].contains(name) {
                candidates[entry.path] = (0, "regenerable_cache")
            } else if ArtifactCatalog.directories.contains(name) {
                let parent = (entry.path as NSString).deletingLastPathComponent
                let names = (childrenByParent[parent] ?? []).filter {
                    ($0.info.st_mode & S_IFMT == S_IFREG || $0.info.st_mode & S_IFMT == S_IFDIR && ($0.path.hasSuffix(".xcodeproj") || $0.path.hasSuffix(".xcworkspace")))
                }.map { ($0.path as NSString).lastPathComponent }
                let markers = Set(names)
                if let (rule, _) = ArtifactCatalog.match(name: name, path: entry.path, markers: markers) {
                    let cost = rule.kind == "node_modules" ? (ArtifactCatalog.lockfiles.contains(where: markers.contains) ? 1 : 3) : rule.kind == "python_venv" ? 3 : 2
                    candidates[entry.path] = (cost, "project_" + rule.kind)
                }
            }
        }
        // Recognize a root that is itself a known cache without inspecting its parent.
        let rootRules = CacheCatalog(homeDirectory: "/", platform: .current).rules
        for root in resolvedRoots {
            for rule in rootRules where root.hasSuffix(rule.path) && (entries[root]?.info.st_mode ?? 0) & S_IFMT == S_IFDIR {
                candidates[root] = (rule.category == .packageCache ? 1 : 3, rule.category == .packageCache ? "known_cache" : "persistent_or_update_data")
            }
        }
        for entry in all where entry.info.st_mode & S_IFMT == S_IFDIR {
            let parent = (entry.path as NSString).deletingLastPathComponent
            if entry.path.hasSuffix("/.build/out"), candidates[parent]?.source == "project_swift_build" { candidates[entry.path] = (2, "project_swift_build_output") }
            if (parent as NSString).lastPathComponent == "_npx", ((parent as NSString).deletingLastPathComponent as NSString).lastPathComponent == ".npm" {
                candidates[entry.path] = (1, "npx_cache_entry")
            }
        }
        let paths = candidates.keys.sorted()
        let volumePaths = Array(Set(paths + Array(projects.keys) + [volumePath])).sorted()
        let volumes = targetInfo != nil ? volumeCollector.inspect(paths: volumePaths, safePaths: volumePaths.map(Optional.some)) :
            VolumeInspection(diagnostics: [], mountsByPath: [:], safeMounts: [], unresolvedSafePath: true)
        func volume(_ path: String, device: UInt64) -> ReclaimPlanVolume { .init(device: device, mountPoint: volumes.mountsByPath[path]) }
        let targetVolume = volume(volumePath, device: targetInfo.map { FileIdentity($0).dev } ?? 0)
        var evidence = [ResourceReportEvidence]()
        var items = [ReclaimPlanItem]()
        var members = [String: [ProjectSpaceEntry]]()
        var newestActivity = [String: Date]()
        for entry in all {
            let activityDate: Date?
            if entry.info.st_mode & S_IFMT == S_IFREG {
                #if os(Linux)
                let changed = entry.info.st_ctim
                #else
                let changed = entry.info.st_ctimespec
                #endif
                // A preserved mtime does not erase a recent content or metadata replacement.
                activityDate = max(modificationDate(entry.info), Date(timeIntervalSince1970: Double(changed.tv_sec) + Double(changed.tv_nsec) / 1e9))
            } else { activityDate = nil }
            var ancestor = entry.path
            while true {
                if candidates[ancestor] != nil { members[ancestor, default: []].append(entry) }
                if candidates[ancestor] != nil || projects[ancestor] != nil, let activityDate {
                    newestActivity[ancestor] = max(newestActivity[ancestor] ?? activityDate, activityDate)
                }
                if ancestor == "/" { break }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
        }
        func accounting(_ selection: [String]) -> SelectedSpaceAccounting {
            var index = SharedSpaceIndex()
            var seen = Set<String>()
            for path in selection {
                for entry in members[path] ?? [] where seen.insert(entry.path).inserted {
                    index.record(path: entry.path, evidence: entry.allocation)
                }
            }
            let mounts = Set(selection.compactMap { volumes.mountsByPath[$0] })
            let inspection = VolumeInspection(diagnostics: volumes.diagnostics.filter { mounts.contains($0.mountPoint) || selection.isEmpty && $0.mountPoint == targetVolume.mountPoint },
                mountsByPath: volumes.mountsByPath, safeMounts: mounts, unresolvedSafePath: selection.contains { volumes.mountsByPath[$0] == nil })
            let estimate = index.estimate()
            return SelectedSpaceAccounting(inspection.accounting(footprintBytes: estimate.footprintBytes, safeFootprintBytes: estimate.footprintBytes,
                allocation: estimate, explicitSelection: !selection.isEmpty))
        }
        for path in paths {
            try Task.checkCancellation()
            let candidate = candidates[path]!
            let files = members[path]!
            let ownVolume = volume(path, device: entries[path]!.identity.dev)
            var codes = [String]()
            var reasons = [String]()
            func exclude(_ code: String, _ reason: String) { codes.append(code); reasons.append(reason) }
            if candidate.cost == 3 { exclude("unverified_recovery", "Persistent data, pending updates or dependency recovery is not verified.") }
            if ownVolume != targetVolume { exclude("other_volume", "This resource is outside the target device and mount; its bytes never offset the goal.") }
            if protectionUnknown { exclude("protection_unresolved", "A requested protection could not be verified.") }
            if protectedPaths.contains(where: { containsPath($0, path) || containsPath(path, $0) }) || files.contains(where: { protectedIDs.contains($0.identity) }) {
                exclude("user_protected", "The operation contains a protected target, its alias or a hard-linked name, or lies inside a protected directory.")
            }
            let owner = entries[path]?.source.projectRoot
            if gaps.contains(where: { gap in
                if gap.code == "mount_skipped", resolvedRoots.contains(where: {
                    containsPath(gap.subject, $0) && containsPath($0, path) && rootDevices[$0].map { UInt64(truncatingIfNeeded: $0) } == ownVolume.device
                }) { return false }
                return gap.code != "allocation_unresolved" && (containsPath(path, gap.subject) || containsPath(gap.subject, path) || owner.map { containsPath($0, gap.subject) } == true)
            }) {
                exclude("incomplete_evidence", "Traversal or protection evidence for this action is incomplete.")
            }
            if !active.gaps.isEmpty { exclude("activity_unknown", "Active resource use could not be fully checked within the requested process visibility.") }
            if active.paths.contains(where: { clue in
                roots.contains(where: { containsPath($0, clue) }) && (containsPath(path, clue) || containsPath(clue, path) || owner.map { containsPath($0, clue) } == true)
            }) { exclude("active_resource", "A visible process references this resource or its project.") }
            let persistentAncestors: Set<String> = [".git", "sessions", "archived_sessions", "models", "userdata", "volumes", "tasks", "acceptance", "evidence", "handoff", "validation"]
            // The explicit path itself is evidence of protected ancestors; no parent traversal is needed.
            // Exclude the known mount prefix so /Volumes/models is not mistaken for a models directory.
            let contentPath = ownVolume.mountPoint.flatMap { containsPath($0, path) ? String(path.dropFirst($0.count)) : nil } ?? path
            let underPersistentData = contentPath.split(separator: "/").contains { persistentAncestors.contains($0.lowercased()) }
            let dependencyContent = candidate.source == "project_node_modules" || candidate.source == "npx_cache_entry"
            let nestedProject = !dependencyContent && files.contains { ProjectMarkers.names.contains(($0.path as NSString).lastPathComponent) }
            let mixed = underPersistentData || nestedProject || files.contains { entry in
                let relative = entry.path == path ? "" : String(entry.path.dropFirst(path.count + 1))
                let name = (entry.path as NSString).lastPathComponent.lowercased()
                let components = relative.split(separator: "/").map { $0.lowercased() }
                let sourceExtensions: Set<String> = ["swift", "rs", "py", "go", "c", "h", "cpp", "m", "mm", "java", "kt", "rb", "js", "jsx", "ts", "tsx", "sh"]
                let extensionName = (entry.path as NSString).pathExtension.lowercased()
                let generatedJavaScript = ["project_js_dist", "project_nextjs_build", "project_nuxt_build"].contains(candidate.source) && ["js", "jsx"].contains(extensionName)
                let viteDependencies = (path as NSString).lastPathComponent == ".vite" && relative.hasPrefix("deps/") && (entries[path + "/deps/_metadata.json"]?.info.st_mode ?? 0) & S_IFMT == S_IFREG
                let mixedSource = !dependencyContent && !generatedJavaScript && !viteDependencies && sourceExtensions.contains(extensionName)
                let persistentFile = ["safetensors", "gguf", "ggml", "pt", "pth", "ckpt", "onnx", "db", "sqlite", "sqlite3"].contains((entry.path as NSString).pathExtension.lowercased())
                let protectedAncestor = components.contains { persistentAncestors.contains($0) }
                return mixedSource || persistentFile || protectedAncestor || ContentProtectionScanner.classify(relative, rootName: (path as NSString).lastPathComponent, info: entry.info) != nil ||
                    name == ".env" || name.hasPrefix(".env.") || ["sessions", "archived_sessions", "models", "userdata", "volumes", "tasks", ".git"].contains(where: components.contains) ||
                    entry.info.st_mode & S_IFMT == S_IFLNK || entry.info.st_mode & S_IFMT != S_IFREG && entry.info.st_mode & S_IFMT != S_IFDIR
            }
            if mixed { exclude("protected_content", "The directory contains protected evidence, sessions, source metadata, persistent data or unverified links.") }
            if let days = preserveRecentDays {
                let activityRoot = owner ?? path
                if let newest = newestActivity[activityRoot] {
                    let stamp = SweepPkgJSON.timestamp(newest)
                    if newest >= generated.addingTimeInterval(-Double(days) * 86400) { exclude("recent_activity", "Verified file activity at \(stamp) is within the preservation window.") }
                    else { reasons.append("Newest verified file activity: " + stamp + "; task activity history is not supplied.") }
                } else { exclude("recent_activity_unknown", "No regular-file activity history is available; directory mtime cannot prove inactivity.") }
            }
            let ref = "e\(evidence.count + 1)"
            evidence.append(.init(id: ref, basis: "observed", source: path, value: "\(files.count) entries; exact-directory scope; process visibility \(metadataOnly ? "none" : requestedPIDs == nil ? "all visible" : "explicit PIDs")", observedAt: SweepPkgJSON.timestamp(generated)))
            let cost = ["regenerate", "download", "compile", "unknown"][candidate.cost]
            items.append(.init(resourceID: ResourceIdentity.path(path), id: path, path: path, grade: codes.contains("user_protected") || mixed ? "protected" : codes.isEmpty ? "safe" : "caution",
                rebuildCost: cost, volume: ownVolume, reasonCodes: codes, reasons: reasons + ["Matched " + candidate.source], evidenceRefs: [ref], parameters: [path],
                impact: "Only the exact directory is a removal preview. Its project and worktree remain; parent removal is mutually exclusive.",
                protectionScope: protectedPaths.sorted(), recovery: cost == "regenerate" ? "Regenerate with the owning tool." : cost == "download" ? "Restore dependencies from the verified lockfile or redownload the cache." : cost == "compile" ? "Rebuild with the project's declared toolchain." : "Recovery is unverified; manual review required.",
                verification: ["checkpoint with all selected --path values and --protect values before any separately approved change", "verify --strict --wait 15 --wait 30; stop expanding removal on integrity changes or new broken links"], spaceAccounting: accounting([path])))
        }
        // Preserve entire projects and worktrees independently from safe, regenerable children.
        for project in projects.values.sorted(by: { $0.root < $1.root }) {
            guard let projectEntry = entries[project.root], !items.contains(where: { $0.id == project.root }) else { continue }
            let ref = "e\(evidence.count + 1)"
            evidence.append(.init(id: ref, basis: "observed", source: project.root, value: "Project markers: " + project.ecosystems.joined(separator: ", ") + "; repository mutation state was not requested."))
            items.append(.init(resourceID: ResourceIdentity.path(project.root), id: project.root, path: project.root, grade: "protected", rebuildCost: "unknown",
                volume: volume(project.root, device: projectEntry.identity.dev), reasonCodes: ["source_or_worktree_unverified"],
                reasons: ["Source and unverified Git/unpushed state must be preserved. Independent safe child actions remain eligible."], evidenceRefs: [ref],
                parameters: [project.root], impact: "Whole-project removal is blocked and mutually exclusive with child actions.", protectionScope: protectedPaths.sorted(),
                recovery: "Unverified", verification: ["Preserve project contents and repository references."]))
        }
        items.sort { $0.id < $1.id }
        var plans = [ReclaimPlan]()
        try Task.checkCancellation()
        for (id, maximumCost) in [("conservative", 0), ("recommended", 2)] {
            let eligible = items.filter { $0.reasonCodes.isEmpty && ["regenerate", "download", "compile"].firstIndex(of: $0.rebuildCost)! <= maximumCost }
            let allowed = eligible.filter { item in
                !eligible.contains { other in
                    guard item.id != other.id, containsPath(item.path, other.path) || containsPath(other.path, item.path) else { return false }
                    let cost = ["regenerate", "download", "compile"].firstIndex(of: item.rebuildCost)!
                    let otherCost = ["regenerate", "download", "compile"].firstIndex(of: other.rebuildCost)!
                    return (otherCost, other.id) < (cost, item.id)
                }
            }
            // Connected file/clone references must participate together; independent single choices can each have zero marginal gain.
            var representative = Array(allowed.indices)
            func root(_ index: Int) -> Int {
                var current = index
                while representative[current] != current { current = representative[current] }
                return current
            }
            var fileOwners = [FileIdentity: Int]()
            struct CloneKey: Hashable { var device: UInt64; var clone: UInt64 }
            var cloneOwners = [CloneKey: Int]()
            for (index, item) in allowed.enumerated() {
                for entry in members[item.path] ?? [] where entry.allocation.isRegular {
                    if let previous = fileOwners[entry.identity] { representative[root(index)] = root(previous) }
                    else { fileOwners[entry.identity] = index }
                    if let clone = entry.allocation.cloneID {
                        let key = CloneKey(device: entry.identity.dev, clone: clone)
                        if let previous = cloneOwners[key] { representative[root(index)] = root(previous) }
                        else { cloneOwners[key] = index }
                    }
                }
            }
            var grouped = [Int: [ReclaimPlanItem]]()
            for index in allowed.indices { grouped[root(index), default: []].append(allowed[index]) }
            var groups = grouped.values.sorted { $0.map(\.id).min()! < $1.map(\.id).min()! }
            var selected = [ReclaimPlanItem]()
            while !groups.isEmpty {
                try Task.checkCancellation()
                let current = accounting(selected.map(\.path)).estimatedImmediateReclaimBytes
                if let current, current >= goalBytes { break }
                func rank(_ group: [ReclaimPlanItem]) -> (Int, Int64, String) {
                    let cost = group.map { ["regenerate", "download", "compile"].firstIndex(of: $0.rebuildCost)! }.max()!
                    let next = accounting(selected.map(\.path) + group.map(\.path)).estimatedImmediateReclaimBytes
                    let marginal = next.map { $0 - (current ?? 0) } ?? -1
                    return (cost, -marginal, group.map(\.id).min()!)
                }
                let index = groups.indices.min { rank(groups[$0]) < rank(groups[$1]) }!
                selected += groups.remove(at: index).sorted { $0.id < $1.id }
            }
            let selection = Set(selected.map(\.id))
            let excluded = items.filter { !selection.contains($0.id) }.map { item -> ReclaimPlanItem in
                var item = item
                if item.reasonCodes.isEmpty {
                    let overlap = selected.contains { containsPath(item.path, $0.path) || containsPath($0.path, item.path) }
                    item.reasonCodes = [overlap ? "mutually_exclusive" : maximumCost == 0 && item.rebuildCost != "regenerate" ? "rebuild_cost_outside_plan" : "goal_already_estimated"]
                    item.reasons.append(overlap ? "Excluded to avoid overlapping parent and child removal actions." : maximumCost == 0 && item.rebuildCost != "regenerate" ? "Conservative plan only includes directly regenerable caches." : "The estimated goal was met before this action.")
                }
                return item
            }
            let space = accounting(selected.map(\.path))
            let estimate = space.estimatedImmediateReclaimBytes
            plans.append(.init(id: id, selected: selected, excluded: excluded, volume: targetVolume, goalBytes: goalBytes,
                spaceAccounting: space, rebuildCost: Array(Set(selected.map(\.rebuildCost))).sorted(),
                goalStatus: estimate.map { $0 >= goalBytes ? "estimated_met" : "shortfall" } ?? "unknown",
                shortfallBytes: estimate.flatMap { $0 < goalBytes ? goalBytes - $0 : nil },
                reasons: ["Greedy selection by rebuild cost, marginal jointly estimated bytes, then stable path; no global optimum is claimed.", "Read-only preview; execution and approval are separate."] + (estimate == nil ? space.confidenceReasons : []),
                selectedCount: selected.count, excludedCount: excluded.count))
        }
        if plans[0].selected?.map(\.id) == plans[1].selected?.map(\.id) { plans[0] = plans[1]; plans[0].id = "conservative_and_recommended"; plans.removeLast() }
        if availableRoots == 0 || targetInfo == nil { plans = [] }
        for plan in plans where plan.goalStatus == "unknown" {
            gaps.append(.init(code: "reclaim_estimate_unknown", subject: plan.id, reason: plan.spaceAccounting.confidenceReasons.joined(separator: "; ")))
        }
        gaps.sort { ($0.subject, $0.code, $0.reason) < ($1.subject, $1.code, $1.reason) }
        var seenGaps = Set<String>()
        gaps = gaps.filter { seenGaps.insert($0.subject + "\0" + $0.code + "\0" + $0.reason).inserted }
        let findings = items.filter { !$0.reasonCodes.isEmpty }.map { item in
            ResourceReportFinding(code: item.reasonCodes[0], severity: item.grade == "protected" ? "blocker" : "warning", subject: item.path, message: item.reasons.joined(separator: " "), evidenceRefs: item.evidenceRefs)
        }.sorted {
            let severity = ["blocker": 0, "warning": 1, "info": 2]
            return (severity[$0.severity]!, $0.subject, $0.code) < (severity[$1.severity]!, $1.subject, $1.code)
        }
        let blockers = findings.filter { $0.severity == "blocker" }
        let blockerCodes = Array(Set(blockers.map(\.code))).sorted()
        var query = ["sweep-pkg", "reclaim", "plan"]
        for root in roots { query += ["--root", root] }
        query += ["--volume", volumePath, "--goal-bytes", String(goalBytes)]
        for input in protect.sorted() { query += ["--protect", input] }
        if let days = preserveRecentDays { query += ["--preserve-recent-days", String(days)] }
        for pid in requestedPIDs ?? [] { query += ["--pid", String(pid)] }
        if metadataOnly { query.append("--local-metadata") }
        query.append("--json")
        try Task.checkCancellation()
        let scope = ReclaimPlanScope(roots: roots, volumePath: volumePath, protect: protect.sorted(),
            preserveRecentDays: preserveRecentDays, pids: requestedPIDs,
            visibility: requestedPIDs == nil ? "all_visible_processes" : "explicit_pids")
        let coverage = availableRoots == 0 || targetInfo == nil ? "unavailable" : gaps.isEmpty ? "complete" : "partial"
        let observationID = coverage == "complete" ? try ReclaimObservation.id(
            scope: scope, plans: plans, protections: protections, entries: all) : nil
        return .init(generatedAt: SweepPkgJSON.timestamp(generated), scope: scope, coverage: coverage, gaps: gaps,
            summary: .init(issueCount: findings.count, blockerCount: blockers.count, gapCount: gaps.count, candidateCount: items.count, planCount: plans.count),
            blockerCodes: blockerCodes, nextQuery: query, observationID: observationID, plans: plans, volumeDiagnostics: volumes.diagnostics, findings: findings, evidence: evidence)
    }
}
