import Foundation

public struct ReclaimAnalyzer: Sendable {
    public typealias PackageScan = @Sendable () async -> (results: [PackageScanResult], metadata: DependencyCollectionResult)

    private let worktreeAnalyzer: WorktreeAnalyzer
    private let artifactsAnalyzer: ArtifactsAnalyzer
    private let cachesAnalyzer: CachesAnalyzer
    private let volumeCollector: VolumeDiagnosticsCollector
    private let packageScan: PackageScan

    public init(worktreeAnalyzer: WorktreeAnalyzer = .init(), artifactsAnalyzer: ArtifactsAnalyzer = .init(),
                cachesAnalyzer: CachesAnalyzer = .init(), volumeCollector: VolumeDiagnosticsCollector = .system,
                packageScan: @escaping PackageScan = {
                    let results = await PackageScanner.shared.scanAll()
                    return (results, await DependencyCollector().collect(for: results))
                }) {
        self.worktreeAnalyzer = worktreeAnalyzer
        self.artifactsAnalyzer = artifactsAnalyzer
        self.cachesAnalyzer = cachesAnalyzer
        self.volumeCollector = volumeCollector
        self.packageScan = packageScan
    }

    public func analyze(roots: [String] = [], includeAIRoots: Bool = true, staleDaysThreshold: Int = 14,
                        top: Int = 20, minBytes: Int64 = 0, includePackages: Bool = true,
                        onlySafe: Bool = false, now: Date = Date()) async -> ReclaimDocument {
        precondition(staleDaysThreshold >= 0 && top >= 0 && minBytes >= 0)
        var items = [ReclaimItem]()
        var warnings = [String]()
        var measurements = [String: DiskFootprint]()
        var unverifiedScopes = Set<String>()
        if includePackages {
            let scan = await packageScan()
            let graph = DependencyGraph(results: scan.results, metadata: scan.metadata)
            let sizes = await DiskUsageAnalyzer.analyzeReclaim(results: scan.results, graph: graph)
            warnings += scan.metadata.warnings
            for provider in scan.results {
                if case .failed(let message) = provider.status { warnings.append("\(provider.providerID): \(message)") }
                if let warning = provider.warning { warnings.append("\(provider.providerID): \(warning)") }
            }
            for size in sizes.packages {
                let id = size.instanceId ?? Package.analysisKey(provider: size.provider, environment: size.environment,
                                                                name: size.name, version: size.version)
                guard let bytes = size.exclusiveBytes, bytes > 0, bytes >= minBytes,
                      graph.node(id: id)?.installedOnRequest == false, graph.directDependents(of: id).isEmpty else { continue }
                items.append(.init(id: "package_orphan:" + id, title: "\(size.name) \(size.version)", source: .packageOrphan,
                                   category: .package, safety: .safe, sizeBytes: bytes, path: size.installPath, staleDays: nil,
                                   reasons: ["Installed as a dependency", "No incoming dependency in the scanned graph"],
                                   suggestedCommand: size.provider == "homebrew_formula" ? "brew autoremove" : nil))
                var footprint = DiskFootprint()
                footprint.files = sizes.reclaimFiles[id] ?? [:]
                footprint.estimated = size.estimated || footprint.physicalBytes != bytes
                measurements["package_orphan:" + id] = footprint
                unverifiedScopes.insert("package_orphan:" + id)
            }
        }

        let trees = await worktreeAnalyzer.analyze(roots: roots, includeAIRoots: includeAIRoots,
            staleDaysThreshold: staleDaysThreshold, onlyReclaimable: false, now: now)
        let linked = trees.worktrees.filter { !$0.isMain && !$0.isLocked && $0.symlinkTargetExists != true }
        let partials = WorktreePartialCleanup(analyzer: artifactsAnalyzer, processChecker: worktreeAnalyzer.processChecker,
                                             threshold: staleDaysThreshold, minBytes: minBytes, now: now)
            .options(for: linked, warnings: &warnings)
        var treePaths = [String]()
        for tree in linked {
            let options = partials[tree.path]
            if tree.safety == .protected {
                guard options != nil else { continue }
            } else {
                guard (tree.sizeBytes > 0 || tree.isPrunable) && tree.sizeBytes >= minBytes else { continue }
            }
            treePaths.append(tree.path)
            items.append(.init(id: "worktree:" + tree.id, title: URL(fileURLWithPath: tree.path).lastPathComponent,
                               source: .worktree, category: .gitWorktree, safety: tree.safety, sizeBytes: tree.sizeBytes,
                               path: tree.path, staleDays: tree.staleDays, reasons: tree.reasons,
                               suggestedCommand: tree.suggestedCommand, partialOptions: options))
        }

        let artifacts = artifactsAnalyzer.analyze(roots: roots, staleDaysThreshold: staleDaysThreshold,
            minBytes: minBytes, onlyReclaimable: true, now: now)
        for artifact in artifacts.artifacts {
            guard !treePaths.contains(where: { containsPath($0, artifact.path) || containsPath(artifact.path, $0) }) else { continue }
            items.append(.init(id: "artifact:" + artifact.id, title: artifact.displayName + " · " + artifact.projectName,
                               source: .artifact, category: artifact.category, safety: artifact.safety, sizeBytes: artifact.sizeBytes,
                               path: artifact.path, staleDays: artifact.staleDays, reasons: artifact.reasons,
                               suggestedCommand: artifact.suggestedCommand))
            if artifact.kind == "swift_build" || artifact.kind == "rust_target" {
                unverifiedScopes.insert("artifact:" + artifact.id)
            }
        }

        let caches = cachesAnalyzer.analyze(categoryFilter: .all, includeMissing: false, now: now)
        var occupied = items.compactMap(\.path).map(entryPath)
        for cache in caches.entries where cache.sizeBytes >= minBytes {
            guard !occupied.contains(where: { containsPath($0, cache.path) || containsPath(cache.path, $0) }) else { continue }
            occupied.append(cache.path)
            items.append(.init(id: "cache:" + cache.id, title: cache.name, source: .cache, category: cache.category,
                               safety: cache.safety, sizeBytes: cache.sizeBytes, path: cache.path, staleDays: nil,
                               reasons: cache.reasons, suggestedCommand: cache.suggestedCommand))
            if cache.suggestedCommand != CacheCatalog.directoryRemovalCommand(cache.path) {
                unverifiedScopes.insert("cache:" + cache.id)
            }
        }
        let scannedRoots = Set(trees.scannedRoots + artifacts.scannedRoots).sorted()
        var allocationReasons = [String]()
        var shared = SharedSpaceIndex()
        for item in items where item.source != .packageOrphan {
            var footprint = DiskFootprint()
            if let path = item.path, fileInfo(path) != nil {
                footprint.walk(path) { path, info in
                    if item.safety == .safe { shared.record(path: path, info: info) }
                }
            }
            if footprint.estimated || footprint.physicalBytes != item.sizeBytes {
                allocationReasons.append("Candidate changed or could not be completely remeasured: " + item.id)
            }
            measurements[item.id] = footprint
        }
        let safe = items.filter { $0.safety == .safe }
        var unknown = [FileIdentity: Int64]()
        for item in safe where item.source == .packageOrphan {
            unknown.merge(measurements[item.id]!.files) { first, _ in first }
        }
        var seen = Set<FileIdentity>()
        var attributed = [String: Int64]()
        for item in items.sorted(by: {
            $0.safety == $1.safety ? $0.id < $1.id : $0.safety.priority > $1.safety.priority
        }) {
            let resolvesPackageFiles = !unknown.isEmpty && item.safety == .safe && item.source != .packageOrphan
            attributed[item.id] = measurements[item.id]!.files.reduce(0) { total, file in
                if resolvesPackageFiles { unknown.removeValue(forKey: file.key) }
                return total + (seen.insert(file.key).inserted ? file.value : 0)
            }
        }
        if safe.contains(where: { unverifiedScopes.contains($0.id) && $0.sizeBytes > 0 }) {
            allocationReasons.append("Some cleanup commands decide their own deletion scope. File readings describe whole candidates")
        }
        let unresolved = unknown.values.reduce(0, +)
        let safePaths = items.filter { $0.safety == .safe && $0.sizeBytes > 0 }.map(\.path)
        let volumes = volumeCollector.inspect(paths: scannedRoots + items.compactMap(\.path), safePaths: safePaths)
        return .init(now: now, roots: scannedRoots, volumes: volumes,
                     staleDaysThreshold: staleDaysThreshold, minBytes: minBytes, items: items, onlySafe: onlySafe, top: top,
                     warnings: warnings + trees.warnings + artifacts.warnings + caches.warnings,
                     attributedBytes: attributed, allocation: shared.estimate(),
                     allocationReasons: allocationReasons, additionalUnresolvedBytes: unresolved)
    }
}
