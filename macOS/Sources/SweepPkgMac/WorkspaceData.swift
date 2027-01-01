import Darwin
import Foundation
import SweepPkgCore
import SweepPkgPresentation

/// A folder and package sources are separate scopes. Only an explicit fixture
/// owns an executable sample. The default launch reads standard receipts only.
enum WorkspaceSource: Sendable {
    case example(SampleFiles)
    case local(folder: URL?, providers: [String], options: ReadOptions = .init())

    var example: SampleFiles? {
        if case .example(let sample) = self { return sample }
        return nil
    }

    var folder: URL? {
        switch self {
        case .example(let sample): sample.project
        case .local(let folder, _, _): folder
        }
    }

    var providers: [String] {
        if case .local(_, let providers, _) = self { return providers }
        return []
    }

    var options: ReadOptions {
        if case .local(_, _, let options) = self { return options }
        return .init()
    }

    func checkScope() throws {
        if example == nil, let folder { try options.scope.check(folder) }
    }

    func display(_ path: String) -> String {
        if example == nil {
            return path.replacingOccurrences(of: options.scope.workspace.path + "/", with: "工作区/")
                .replacingOccurrences(of: NSHomeDirectory() + "/", with: "~/")
        }
        guard let sample = example, path.hasPrefix(sample.base.path + "/") else { return path }
        return "示例/" + path.dropFirst(sample.base.path.count + 1)
    }

    // This fictional volume describes the fixture only. Never query system snapshots,
    // running apps or real package managers to populate the demonstration.
    var volumes: VolumeDiagnosticsCollector {
        guard example != nil else { return .localMetadata }
        return VolumeDiagnosticsCollector { paths in
            let volume = VolumeDiagnostic(mountPoint: "/Sample", fileSystemType: "example",
                                          localSnapshotStatus: .unsupported, deletedOpenFileCount: 0)
            return Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) })
        }
    }

    func readSpace() throws -> SpaceData? {
        guard let folder else { return nil }
        try checkScope()
        let analyzer: DiskTreeAnalyzer
        if let sample = example {
            analyzer = DiskTreeAnalyzer(homeDirectory: sample.base.path, processChecker: .init { _ in [:] },
                                        volumeCollector: volumes, pnpmVersion: { nil })
        } else {
            analyzer = .localMetadata
        }
        let tree = try analyzer.report(root: folder.path, maxDepth: options.depth, topChildren: options.children,
                                       minPercent: options.minimumPercent)
        try Task.checkCancellation()
        try checkScope()
        let inventory = try ProjectSpaceInspector().inventory(root: folder.path)
        return SpaceData(disk: DiskProjection(tree), inventory: InventoryProjection(inventory))
    }

    func readPackages() async throws -> PackageProjection? {
        if let sample = example { return try await SamplePackages.read(root: sample.base) }
        guard !providers.isEmpty else { return nil }
        let analyzer = PackageGraphAnalyzer()
        if options.metadataOnly {
            let scans = try options.scope.inventory.read(providerIDs: providers)
            return PackageProjection(try await analyzer.observe(results: scans, includeSizes: options.includeSizes), checkPaths: true)
        }
        let current = ScanOptions(includeMultipleEnvironments: false, workingDirectory: "/")
        return PackageProjection(try await analyzer.observe(providerIDs: providers, options: current,
                                                              includeSizes: options.includeSizes), checkPaths: true)
    }

    func preview(protected: [String] = []) throws -> PlanProjection {
        guard let folder else { throw ExampleError.notEligible }
        try checkScope()
        if example == nil {
            for path in protected { try options.scope.checkTarget(path, under: folder) }
            return PlanProjection(try ReclaimPlanner.localMetadata.preview(
                roots: [folder.path], volume: folder.path, goalBytes: options.goalBytes,
                protect: protected, preserveRecentDays: options.preserveDays))
        }
        let protect = example.map { [$0.protectedSource.path] } ?? []
        let plan = try ReclaimPlanner(volumeCollector: volumes).preview(
            roots: [folder.path], volume: folder.path, goalBytes: 2_000_000, protect: protect,
            pids: [getpid()])
        return PlanProjection(plan)
    }
}

extension InventoryProjection {
    var occupancy: (label: String, bytes: Int64?) {
        switch report.coverage {
        case .unavailable: ("项目空间 · 无法读取", nil)
        case .partial: ("已观察占用 · 部分数据", accounting.footprintBytes)
        case .complete:
            accounting.measurementComplete
                ? ("项目资源占用", accounting.stableFootprintBytes)
                : ("已观察占用 · 部分数据", accounting.footprintBytes)
        }
    }
}

struct SpaceData: Sendable {
    let disk: DiskProjection
    let inventory: InventoryProjection

    var root: DiskTreeNode { disk.report.document.root }
    var isComplete: Bool { disk.report.coverage == .complete && inventory.report.coverage == .complete }
}

struct WorkspaceData: Sendable {
    let source: WorkspaceSource
    let space: SpaceData?
    let packages: PackageProjection?

    private(set) var folderFailure: String?
    private(set) var packageFailure: String?

    enum Part { case all, folder, packages }

    static func read(_ request: WorkspaceSource?, retaining previous: Self? = nil, updating part: Part = .all) async throws -> Self {
        try Task.checkCancellation()
        let source = try request ?? .example(SampleFiles())
        let prior = previous?.source.example == nil && source.example == nil ? previous : nil
        var space = prior?.space
        var packages = prior?.packages
        var folderFailure = prior?.folderFailure
        var packageFailure = prior?.packageFailure
        if part != .packages {
            try Task.checkCancellation()
            do {
                space = try source.readSpace()
                folderFailure = nil
            } catch {
                guard source.example == nil, !(error is CancellationError) else { throw error }
                space = nil
                folderFailure = source.display(error.localizedDescription)
            }
        }
        if part != .folder {
            try Task.checkCancellation()
            do {
                packages = try await source.readPackages()
                packageFailure = nil
            } catch {
                guard source.example == nil, !(error is CancellationError) else { throw error }
                packages = nil
                packageFailure = source.display(error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        return Self(source: source, space: space, packages: packages, folderFailure: folderFailure, packageFailure: packageFailure)
    }

    var gapCount: Int { gaps.count + [folderFailure, packageFailure].compactMap { $0 }.count }

    var gaps: [ResourceReportGap] {
        (space?.disk.report.gaps ?? []) + (space?.inventory.report.gaps ?? []) + (packages?.report.gaps ?? [])
    }
}
