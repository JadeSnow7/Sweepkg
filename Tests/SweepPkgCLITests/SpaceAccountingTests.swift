import Foundation
@testable import SweepPkgCLI
import SweepPkgCore
import Testing

struct SpaceAccountingTests {
    @Test func snapshotsOnHiddenCandidatesAffectBothReports() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, size) in [("small", 8192), ("large", 65536)] {
            let project = root.appendingPathComponent(name)
            let build = project.appendingPathComponent(".build")
            try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
            try Data().write(to: project.appendingPathComponent("Package.swift"))
            try Data(repeating: 1, count: size).write(to: build.appendingPathComponent("tool"))
        }
        let snapshots = VolumeDiagnostic(mountPoint: "/Volumes/Backup", fileSystemType: "apfs",
                                         localSnapshotStatus: .supported, snapshots: [.init(name: "local")])
        let system = VolumeDiagnostic(mountPoint: "/", fileSystemType: "ext4", localSnapshotStatus: .unsupported)
        let collector = VolumeDiagnosticsCollector { paths in
            Dictionary(uniqueKeysWithValues: paths.map { ($0, $0.hasSuffix("/small/.build") ? snapshots : system) })
        }
        let disk = try DiskTreeAnalyzer(processChecker: .init { _ in [:] }, volumeCollector: collector, pnpmVersion: { nil })
            .analyze(targetPath: root.path, maxDepth: 0, staleDaysThreshold: 0)
        let analyzer = ReclaimAnalyzer(worktreeAnalyzer: .init(processChecker: .init { _ in [:] }),
                                       cachesAnalyzer: .init(homeDirectory: root.path, processChecker: .init { _ in [:] }, pnpmVersion: { nil }),
                                       volumeCollector: collector)
        let reclaim = await analyzer.analyze(roots: [root.path], includeAIRoots: false, staleDaysThreshold: 0,
                                             top: 1, includePackages: false)
        #expect(disk.root.children == nil && disk.summary.reclaimableBytes > 0)
        #expect(reclaim.summary.safeCount == 2 && reclaim.items.count == 1)
        #expect(reclaim.items.first?.path?.hasSuffix("/large/.build") == true)
        #expect(disk.volumeDiagnostics == [system, snapshots] && reclaim.volumeDiagnostics == disk.volumeDiagnostics)
        #expect(disk.spaceAccounting.footprintBytes == disk.summary.totalPhysicalBytes)
        #expect(disk.spaceAccounting.safeFootprintBytes == disk.summary.reclaimableBytes)
        #expect(reclaim.spaceAccounting.footprintBytes == reclaim.summary.totalBytes)
        #expect(reclaim.spaceAccounting.safeFootprintBytes == reclaim.summary.safeBytes)
        let style = TerminalStyle(enabled: false)
        for (data, text) in [(try SweepPkgJSON.encode(disk), TextFormatter.disk(disk, style: style)),
                             (try SweepPkgJSON.encode(reclaim), TextFormatter.reclaim(reclaim, style: style))] {
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["schemaVersion"] as? Int == 2)
            let space = try #require(object["spaceAccounting"] as? [String: Any])
            #expect(space["estimatedImmediateReclaimBytes"] == nil)
            #expect(space["reclaimConfidence"] as? String == "low")
            #expect(space["mayBeDelayedBySnapshots"] as? Bool == true)
            for field in ["privateBytes", "reclaimableSharedBytes", "retainedSharedBytes", "unresolvedBytes"] {
                #expect(space[field] as? Int64 != nil)
            }
            #expect(text.contains("Directory footprint:") && text.contains("Estimated immediate reclaim: unknown"))
            #expect(text.contains("Reclaim confidence: low"))
            #expect(text.contains("File allocation · Private ") && text.contains(" · Retained ") && text.contains(" · Unresolved "))
            #expect(text.contains("Warning: 1 APFS local snapshot") && text.contains("/Volumes/Backup"))
        }
    }
}
