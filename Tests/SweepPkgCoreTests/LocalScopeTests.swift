import Foundation
import Testing
@testable import SweepPkgCore

struct LocalScopeTests {
    @Test func scopedVolumesAndPlanDoNotAssumeInactivity() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SweepPkg-scoped-\(UUID().uuidString)")
        let output = root.appendingPathComponent(".build")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("Package.swift"))
        try Data(repeating: 10, count: 16_384).write(to: output.appendingPathComponent("binary.o"))
        let disk = try DiskTreeAnalyzer.localMetadata.report(root: root.path)
        #expect(disk.document.summary.fileCount == 2)
        let estimate = try ReclaimEstimator(volumeCollector: .localMetadata).report(paths: [output.path])
        #expect(estimate.document.totalFootprintBytes > 0)
        #expect(estimate.document.spaceAccounting.estimatedImmediateReclaimBytes == nil)
        let plan = try ReclaimPlanner.localMetadata.preview(roots: [root.path], volume: root.path, goalBytes: 12345)
        #expect(plan.coverage == .partial)
        #expect(plan.document.scope.pids == [])
        #expect(plan.document.nextQuery.contains("--local-metadata"))
        #expect(plan.document.observationID == nil)
        #expect(plan.gaps.contains { $0.code == "activity_not_queried" })
        #expect(plan.document.plans.allSatisfy { $0.selected?.isEmpty == true })
        #expect(plan.document.plans.flatMap { $0.excluded ?? [] }.contains { $0.reasonCodes.contains("activity_unknown") })
        #expect(throws: ProjectInspectionError.self) {
            try ReclaimPlanner.localMetadata.preview(roots: [root.path], volume: root.path, goalBytes: 1, pids: [1])
        }
        let volumes = disk.document.volumeDiagnostics + estimate.document.volumeDiagnostics + (plan.document.volumeDiagnostics ?? [])
        #expect(!volumes.isEmpty)
        #expect(volumes.allSatisfy { $0.snapshots == nil && $0.deletedOpenFileCount == nil && $0.vmVolumeUsedBytes == nil })
    }

    @Test func allocationAndSizeRemeasurementsRespectTheSameDevice() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("SweepPkg-mount-\(UUID().uuidString)")
        try Data(repeating: 23, count: 8192).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let device = try #require(fileInfo(file.path)).st_dev
        let foreign = device &+ 1
        var skipped = DiskFootprint()
        skipped.walk(file.path, allowedDevice: foreign)
        #expect(skipped.estimated && skipped.files.isEmpty)
        let denied = AllocationMeasurement.scan(paths: [file.path], allowedDevice: foreign)
        #expect(denied.footprint.estimated && denied.footprint.physicalBytes == 0)
        let allowed = AllocationMeasurement.scan(paths: [file.path], allowedDevice: device)
        #expect(!allowed.footprint.estimated && allowed.footprint.physicalBytes > 0)
    }
}
