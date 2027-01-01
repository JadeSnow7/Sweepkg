import Foundation

public struct PackageGraphRequestError: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

public extension PackageScanResult {
    /// Preserve the strict v0.4.0 rule, including incomplete nested environments.
    var hasIncompleteScan: Bool {
        func failed(_ status: Status, complete: Bool) -> Bool {
            if case .failed = status { return true }
            return !complete
        }
        return failed(status, complete: isComplete) || environments.contains { failed($0.status, complete: $0.isComplete) }
    }
}

extension PackageScanResult {
    /// Reuse the same source evidence for the agent envelope and the ordinary
    /// local JSON documents that have no provider records of their own.
    var sourceGaps: [ResourceReportGap] {
        var gaps = [ResourceReportGap]()
        func check(_ status: PackageScanResult.Status, _ complete: Bool, _ warning: String?, _ subject: String) {
            switch status {
            case .failed(let message):
                gaps.append(.init(code: "provider_failed", subject: subject, reason: message))
            case .notInstalled:
                let reason = localDependencies == nil ? "The requested provider is not installed."
                    : "No standard installation directory was found."
                gaps.append(.init(code: "provider_unavailable", subject: subject, reason: reason))
            case .ok where !complete:
                gaps.append(.init(code: "provider_incomplete", subject: subject, reason: warning ?? "Incomplete package scan."))
            case .ok:
                if let warning { gaps.append(.init(code: "provider_warning", subject: subject, reason: warning)) }
            }
        }
        check(status, isComplete, warning, providerID)
        for env in environments {
            check(env.status, env.isComplete, env.warning, providerID + "/" + env.id)
        }
        return gaps
    }

    var localSourceWarnings: [String] {
        guard localDependencies != nil else { return [] }
        return sourceGaps.map { "[\($0.code)] \($0.subject): \($0.reason)" }
    }
}

/// An immutable capture shared by inventory, search, graph, snapshot and impact views.
/// Runtime details and resolved sizes are kept in memory, outside the published schemas.
public struct PackageObservation: Sendable {
    public let results: [PackageScanResult]
    public let metadata: DependencyCollectionResult
    public let graph: DependencyGraph
    public let sizes: DiskUsageReport?
    public let report: ResourceReport<GraphDocument>

    /// A fully read empty source has known zero occupancy. Missing providers
    /// and unmeasured packages cannot establish zero, even when no rows remain.
    public func measuredBytes(for provider: String? = nil) -> Int64? {
        guard let sizes else { return nil }
        if let provider {
            guard let record = sizes.byProvider.first(where: { $0.provider == provider }) else { return nil }
            if sizes.packages.contains(where: { $0.provider == provider && $0.ownBytes != nil }) {
                return record.totalBytes
            }
        } else if sizes.summary.measuredPackages > 0 {
            return sizes.summary.totalBytes
        }
        let selected = results.filter { provider == nil || $0.providerID == provider }
        guard !selected.isEmpty, selected.allSatisfy({ $0.status == .ok && !$0.hasIncompleteScan && $0.packages.isEmpty })
        else { return nil }
        return 0
    }

    public var snapshot: SnapshotDocument {
        SnapshotDocument(results: results, dependencies: metadata, generatedAt: report.document.generatedAt)
    }
}

/// One metadata collection, dependency resolution and optional occupancy measurement per graph.
public struct PackageGraphAnalyzer: Sendable {
    private let collector: DependencyCollector

    public init(collector: DependencyCollector = .init()) {
        self.collector = collector
    }

    /// For interactive and agent clients, validate the entire explicit scope before probing
    /// any environment. The caller supplies paths directly. No saved registry is consulted.
    public func report(providerIDs: [String], options: ScanOptions = .init(), includeSizes: Bool = true,
                       scanner: PackageScanner = .shared) async throws -> ResourceReport<GraphDocument> {
        try await observe(providerIDs: providerIDs, options: options, includeSizes: includeSizes, scanner: scanner).report
    }

    public func observe(providerIDs: [String], options: ScanOptions = .init(), includeSizes: Bool = true,
                        scanner: PackageScanner = .shared) async throws -> PackageObservation {
        try Task.checkCancellation()
        guard !providerIDs.isEmpty else { throw PackageGraphRequestError("Choose at least one provider.") }
        let paths = options.extraEnvironmentPaths
        if options.onlyExplicitEnvironments && paths.isEmpty {
            throw PackageGraphRequestError("An explicit environment path is required.")
        }
        if !options.includeMultipleEnvironments && !paths.isEmpty {
            throw PackageGraphRequestError("Current-environment discovery cannot be combined with additional paths.")
        }
        let providers = await scanner.providersSnapshot()
        for id in providerIDs {
            guard let provider = providers.first(where: { $0.id == id }) else {
                throw PackageGraphRequestError("Unknown provider '\(id)'. Available providers: \(providers.map(\.id).joined(separator: ", ")).")
            }
            if !paths.isEmpty && !provider.supportsExplicitEnvironmentPaths {
                throw PackageGraphRequestError("Provider '\(id)' cannot honor explicit environment paths.")
            }
        }
        let base = URL(fileURLWithPath: options.workingDirectory, isDirectory: true)
        for path in paths {
            guard !path.isEmpty, !path.utf8.contains(0),
                  FileManager.default.fileExists(atPath: URL(fileURLWithPath: path, relativeTo: base).path)
            else { throw PackageGraphRequestError("Provide an existing nonempty environment path.") }
        }
        try Task.checkCancellation()
        let results = await scanner.scan(providerIDs: providerIDs, options: options)
        return try await observe(results: results, includeSizes: includeSizes)
    }

    public func report(results: [PackageScanResult], includeSizes: Bool = true) async throws -> ResourceReport<GraphDocument> {
        try await observe(results: results, includeSizes: includeSizes).report
    }

    public func observe(results: [PackageScanResult], includeSizes: Bool = true) async throws -> PackageObservation {
        try Task.checkCancellation()
        let metadata = await collector.collect(for: results)
        try Task.checkCancellation()
        let graph = DependencyGraph(results: results, metadata: metadata)
        let sizes = includeSizes ? await DiskUsageAnalyzer.analyze(results: results, graph: graph) : nil
        try Task.checkCancellation()
        let document = GraphDocument(results: results, graph: graph, sizes: sizes, warnings: metadata.warnings)
        var gaps = document.warnings.filter { !graph.localWarnings.contains($0) }.map { ResourceReportGap(code: "graph_warning", subject: "graph", reason: $0) }
        gaps += results.flatMap(\.sourceGaps)
        for size in sizes?.packages ?? [] where size.sizeUnavailable == true || size.estimated {
            let missing = size.sizeUnavailable == true
            gaps.append(.init(code: missing ? "package_size_unavailable" : "package_size_estimated",
                              subject: size.instanceId ?? size.provider + "/" + size.name,
                              reason: missing ? "Package occupancy could not be measured." : "Package occupancy is estimated."))
        }
        if results.isEmpty {
            gaps.append(.init(code: "no_provider_results", subject: "graph", reason: "No provider returned a scan result."))
        }
        if results.contains(where: { $0.localDependencies != nil }) {
            for node in graph.nodes {
                if metadata.byInstanceId[node.id] == nil && node.providerID != "homebrew_cask" {
                    gaps.append(.init(code: "dependency_metadata_unavailable", subject: node.id,
                                      reason: "Dependency metadata was missing for this installation."))
                }
                let count = graph.unresolvedDependencies(of: node.id).count
                if count > 0 {
                    gaps.append(.init(code: "unresolved_dependency", subject: node.id,
                                      reason: "\(count) declared dependencies were not resolved in the observed environment."))
                }
            }
        }
        let available = results.contains { $0.status == .ok || !$0.packages.isEmpty }
        let report = ResourceReport(document, phase: .scan, coverage: !available ? .unavailable : gaps.isEmpty ? .complete : .partial, gaps: gaps)
        return PackageObservation(results: results, metadata: metadata, graph: graph, sizes: sizes, report: report)
    }
}
