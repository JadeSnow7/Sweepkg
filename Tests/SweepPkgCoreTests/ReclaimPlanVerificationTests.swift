import Foundation
import XCTest
@testable import SweepPkgCore

final class ReclaimPlanVerificationTests: XCTestCase, @unchecked Sendable {
    func testOfflineReceiptsPreserve64MiBEstimate63MiBGainAndIntegrityFailures() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let mib: Int64 = 1_048_576
        let selected = root.appendingPathComponent("selected").path
        let protected = root.appendingPathComponent("protected").path
        let project = root.appendingPathComponent("project").path
        func receipt(after: Bool, changedProtection: Bool, newBroken: Bool) -> ReclaimCheckpointDocument {
            var document = ReclaimCheckpointDocument(schemaVersion: 2, kind: "reclaim_checkpoint", generatedAt: SweepPkgJSON.timestamp(), tool: ToolInfo(),
                targets: [.init(path: selected, exists: !after, footprintBytes: after ? 0 : 64 * mib, fileCount: after ? 0 : 1, isComplete: true, volumeMountPoint: "/fixture")],
                totalFootprintBytes: after ? 0 : 64 * mib,
                volumeDiagnostics: [.init(mountPoint: "/fixture", fileSystemType: "apfs", availableBytes: after ? 163 * mib : 100 * mib,
                    usedBytes: after ? 837 * mib : 900 * mib, localSnapshotStatus: .supported, snapshots: [], deletedOpenFileCount: 0)],
                protectedTargets: [.init(path: protected, exists: true, isComplete: true, fileCount: 1,
                    entries: [.init(relativePath: ".", entryType: .file, permissions: 0o600, sizeBytes: 1, sha256: String(repeating: after && changedProtection ? "b" : "a", count: 64), symlinkTarget: nil)])],
                repositories: [], projectBaselines: [.init(projectPath: project, isComplete: true,
                    existingBrokenLinks: after && newBroken ? [.init(linkPath: project + "/link", targetPath: selected)] : [])], warnings: [])
            if !after {
                document.spaceAccounting = SelectedSpaceAccounting(.init(footprintBytes: 64 * mib, safeFootprintBytes: 64 * mib,
                    estimatedImmediateReclaimBytes: 64 * mib, mayBeDelayedBySnapshots: false, reclaimConfidence: .medium, confidenceReasons: [],
                    privateBytes: 64 * mib, reclaimableSharedBytes: 0, retainedSharedBytes: 0, unresolvedBytes: 0))
            }
            return document
        }
        let before = root.appendingPathComponent("before.json")
        try ReclaimCheckpointStore.save(receipt(after: false, changedProtection: false, newBroken: false), to: before)
        let verifier = ReclaimVerifier(volumeCollector: .init { _ in XCTFail("Offline verification must not inspect live volumes"); return [:] })
        for changed in [false, true] {
            let after = root.appendingPathComponent(changed ? "after-changed.json" : "after-intact.json")
            try ReclaimCheckpointStore.save(receipt(after: true, changedProtection: changed, newBroken: changed), to: after)
            let result = try await verifier.verify(beforeFile: before.path, afterFile: after.path)
            XCTAssertEqual(result.baselineSpaceAccounting?.estimatedImmediateReclaimBytes, 64 * mib)
            XCTAssertEqual(result.volumeDeltas.first?.availableDeltaBytes, 63 * mib)
            XCTAssertEqual(result.volumeDeltas.first?.availableDeltaMinusEstimateBytes, -mib)
            XCTAssertEqual(result.targetDeltas.first?.existsAfter, false)
            XCTAssertEqual(result.integrity.passed, !changed)
            if changed {
                XCTAssertEqual(result.integrity.modifiedProtectedPaths, [protected])
                XCTAssertEqual(result.affectedProjects?.first?.brokenSymlinkCount, 1)
                XCTAssertTrue(result.recommendations.contains { $0.contains("affected projects") })
            }
        }
    }
}
