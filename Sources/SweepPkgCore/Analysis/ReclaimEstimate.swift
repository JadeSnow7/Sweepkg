import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct SelectedSpaceAccounting: Codable, Sendable, Equatable {
    public let footprintBytes: Int64
    public let estimatedImmediateReclaimBytes: Int64?
    public let mayBeDelayedBySnapshots: Bool
    public let reclaimConfidence: ReclaimConfidence
    public let confidenceReasons: [String]
    public let privateBytes: Int64?
    public let reclaimableSharedBytes: Int64?
    public let retainedSharedBytes: Int64?
    public let unresolvedBytes: Int64?

    init(_ accounting: SpaceAccounting) {
        footprintBytes = accounting.footprintBytes
        estimatedImmediateReclaimBytes = accounting.estimatedImmediateReclaimBytes
        mayBeDelayedBySnapshots = accounting.mayBeDelayedBySnapshots
        reclaimConfidence = accounting.reclaimConfidence
        confidenceReasons = accounting.confidenceReasons
        privateBytes = accounting.privateBytes
        reclaimableSharedBytes = accounting.reclaimableSharedBytes
        retainedSharedBytes = accounting.retainedSharedBytes
        unresolvedBytes = accounting.unresolvedBytes
    }

    func isValid(for footprint: Int64) -> Bool {
        let counts = [privateBytes, reclaimableSharedBytes, retainedSharedBytes, unresolvedBytes]
        guard footprintBytes == footprint, footprint >= 0,
              counts.compactMap({ $0 }).allSatisfy({ $0 >= 0 }) else { return false }
        var sum: Int64 = 0
        for bytes in counts.compactMap({ $0 }) {
            let addition = sum.addingReportingOverflow(bytes)
            guard !addition.overflow else { return false }
            sum = addition.partialValue
        }
        guard sum <= footprint else { return false }
        if let estimate = estimatedImmediateReclaimBytes {
            guard estimate >= 0, estimate <= footprint, !mayBeDelayedBySnapshots,
                  reclaimConfidence == .high || reclaimConfidence == .medium,
                  let own = privateBytes, reclaimableSharedBytes == 0, retainedSharedBytes != nil,
                  unresolvedBytes == 0, sum == footprint || (retainedSharedBytes ?? 0) > 0 else { return false }
            guard own == estimate else { return false }
        }
        return true
    }
}

public struct ReclaimEstimateDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim_estimate"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let targets: [CheckpointPathMeasurement]
    public let totalFootprintBytes: Int64
    public let spaceAccounting: SelectedSpaceAccounting
    public let volumeDiagnostics: [VolumeDiagnostic]
    public let isComplete: Bool
    public let warnings: [String]
}

public struct ReclaimEstimator: Sendable {
    private let volumeCollector: VolumeDiagnosticsCollector

    public init(volumeCollector: VolumeDiagnosticsCollector = .system) { self.volumeCollector = volumeCollector }

    public func estimate(paths: [String]) -> ReclaimEstimateDocument {
        precondition(!paths.isEmpty && paths.allSatisfy { !$0.isEmpty && !$0.utf8.contains(0) })
        let selection = ReclaimSelectionMeasurement.measure(paths: paths, volumeCollector: volumeCollector,
                                                             collectAllocation: true, missingIsIncomplete: true)
        return .init(generatedAt: SweepPkgJSON.timestamp(), targets: selection.targets,
                     totalFootprintBytes: selection.totalFootprintBytes, spaceAccounting: selection.spaceAccounting!,
                     volumeDiagnostics: selection.volumeDiagnostics, isComplete: selection.targets.allSatisfy(\.isComplete),
                     warnings: selection.warnings)
    }
}

struct ReclaimSelectionMeasurement {
    let targets: [CheckpointPathMeasurement]
    let totalFootprintBytes: Int64
    let spaceAccounting: SelectedSpaceAccounting?
    let volumeDiagnostics: [VolumeDiagnostic]
    let warnings: [String]

    static func roots(_ paths: [String]) -> [String] {
        Set(paths.map { URL(fileURLWithPath: $0, isDirectory: false).absoluteURL.standardized.path }).sorted()
    }

    static func volumePath(_ path: String) -> String {
        var probe = path
        while probe != "/" {
            if let info = fileInfo(probe), info.st_mode & S_IFMT != S_IFLNK { break }
            probe = (probe as NSString).deletingLastPathComponent
        }
        return probe
    }

    static func measure(paths: [String], volumeCollector: VolumeDiagnosticsCollector, collectAllocation: Bool,
                        missingIsIncomplete: Bool) -> Self {
        let paths = roots(paths)
        let indices = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($0.element, $0.offset) })
        var footprints = paths.map { _ in DiskFootprint() }
        var exists = paths.map { _ in false }
        var original: [String: stat] = [:]
        var warnings = [String]()
        var allocationReasons = [String]()
        var total = DiskFootprint()
        var shared = SharedSpaceIndex()
        var rootsToVisit = [String]()
        var directoryStack = [String]()
        let ordered = paths.indices.sorted {
            paths[$0].split(separator: "/").lexicographicallyPrecedes(paths[$1].split(separator: "/"))
        }
        for index in ordered {
            if Task.isCancelled { break }
            let path = paths[index]
            guard let info = fileInfo(path) else {
                let missing = errno == ENOENT || errno == ENOTDIR
                footprints[index].estimated = !missing || missingIsIncomplete
                if collectAllocation { allocationReasons.append("Selected path is absent or unreadable: " + path) }
                if !missing || missingIsIncomplete { warnings.append("Cannot inspect selected path: " + path) }
                continue
            }
            exists[index] = true
            original[path] = info
            while let ancestor = directoryStack.last, !containsPath(ancestor, path) { directoryStack.removeLast() }
            if directoryStack.isEmpty { rootsToVisit.append(path) }
            if info.st_mode & S_IFMT == S_IFDIR { directoryStack.append(path) }
        }
        var visited = Set<Int>()
        traversal: for root in rootsToVisit {
            let rootDevice = original[root]!.st_dev
            var pending = [(path: root, owners: [Int]())]
            while let (path, inheritedOwners) = pending.popLast() {
                if Task.isCancelled { break traversal }
                var owners = inheritedOwners
                if let index = indices[path] { owners.append(index); visited.insert(index) }
                guard let info = fileInfo(path) else {
                    for index in owners { footprints[index].estimated = true }
                    warnings.append("Cannot inspect selected path: " + path)
                    allocationReasons.append("Selected files changed during measurement")
                    continue
                }
                if let previous = original[path], FileIdentity(previous) != FileIdentity(info) ||
                    previous.st_blocks != info.st_blocks || previous.st_nlink != info.st_nlink {
                    for index in owners { footprints[index].estimated = true }
                    allocationReasons.append("Selected files changed during measurement")
                }
                total.add(info)
                for index in owners { footprints[index].add(info) }
                if collectAllocation { shared.record(path: path, info: info) }
                guard info.st_dev == rootDevice else {
                    for index in owners { footprints[index].estimated = true }
                    warnings.append("Nested mounted filesystem was not traversed: " + path)
                    allocationReasons.append("Selected scope crosses a nested mounted filesystem")
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                do {
                    pending.append(contentsOf: try directoryNames(at: path).map { ((path as NSString).appendingPathComponent($0), owners) })
                } catch {
                    for index in owners { footprints[index].estimated = true }
                    warnings.append("Cannot read selected directory: " + path)
                }
            }
        }
        for index in paths.indices where exists[index] && !visited.contains(index) {
            footprints[index].estimated = true
            warnings.append("Selected path was not reached without following a symlink or crossing a mount: " + paths[index])
        }
        let cancelled = Task.isCancelled
        if cancelled {
            for index in footprints.indices { footprints[index].estimated = true }
            warnings.append("Selection measurement was cancelled")
        }
        let probes = cancelled ? paths : paths.map(volumePath)
        let collector = cancelled ? VolumeDiagnosticsCollector { _ in [:] } : volumeCollector
        let volumes = collector.inspect(paths: probes, safePaths: probes.map(Optional.some))
        let targets = paths.indices.map { index in
            let mount = volumes.mountsByPath[probes[index]]
            if mount == nil { warnings.append("Cannot determine volume for " + paths[index]) }
            return CheckpointPathMeasurement(path: paths[index], exists: exists[index], footprintBytes: footprints[index].physicalBytes,
                                             fileCount: footprints[index].fileCount, isComplete: !footprints[index].estimated,
                                             volumeMountPoint: mount)
        }
        warnings += volumes.diagnostics.flatMap(\.warnings)
        if footprints.contains(where: \.estimated) { allocationReasons.append("Selected file traversal is incomplete") }
        let accounting = collectAllocation && !paths.isEmpty ? SelectedSpaceAccounting(volumes.accounting(
            footprintBytes: total.physicalBytes, safeFootprintBytes: total.physicalBytes,
            allocation: shared.estimate(), allocationReasons: Array(Set(allocationReasons)).sorted(), explicitSelection: true)) : nil
        return .init(targets: targets, totalFootprintBytes: total.physicalBytes, spaceAccounting: accounting,
                     volumeDiagnostics: volumes.diagnostics, warnings: Array(Set(warnings)).sorted())
    }
}
