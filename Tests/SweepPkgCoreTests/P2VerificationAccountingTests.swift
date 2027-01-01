import Foundation
@testable import SweepPkgCore
import Testing

struct P2VerificationAccountingTests {
    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(value)) as? [String: Any])
    }

    private func accounting(estimate: Int64? = 100) -> [String: Any] {
        var result: [String: Any] = ["footprintBytes": 100, "privateBytes": estimate ?? 0,
                                    "reclaimableSharedBytes": 0, "retainedSharedBytes": estimate == 0 ? 100 : 0,
                                    "unresolvedBytes": estimate == nil ? 100 : 0,
                                    "mayBeDelayedBySnapshots": false, "reclaimConfidence": "medium", "confidenceReasons": []]
        if let estimate { result["estimatedImmediateReclaimBytes"] = estimate }
        return result
    }

    private func checkpoint(path: String, exists: Bool, available: Int64) -> ReclaimCheckpointDocument {
        .init(schemaVersion: 2, kind: "reclaim_checkpoint", generatedAt: SweepPkgJSON.timestamp(), tool: ToolInfo(),
              targets: [.init(path: path, exists: exists, footprintBytes: exists ? 100 : 0, fileCount: exists ? 1 : 0,
                              isComplete: true, volumeMountPoint: "/data")], totalFootprintBytes: exists ? 100 : 0,
              volumeDiagnostics: [.init(mountPoint: "/data", fileSystemType: "apfs", availableBytes: available,
                                        usedBytes: 1000 - available, localSnapshotStatus: .supported,
                                        snapshots: [], deletedOpenFileCount: 0)],
              protectedTargets: [], repositories: [], projectBaselines: nil, warnings: [])
    }

    @Test func offlineVerificationCarriesBaselineAndSignedEstimateDifference() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 100))
        before["spaceAccounting"] = accounting()
        try JSONSerialization.data(withJSONObject: before).write(to: baseline)
        try ReclaimCheckpointStore.save(checkpoint(path: f.path("selected"), exists: false, available: 180), to: after)
        let verifier = ReclaimVerifier(volumeCollector: .init { _ in Issue.record("Offline verification probed a volume"); return [:] })
        let report = try object(await verifier.verify(beforeFile: baseline.path, afterFile: after.path))
        let carried = try #require(report["baselineSpaceAccounting"] as? [String: Any])
        #expect(carried["estimatedImmediateReclaimBytes"] as? Int64 == 100)
        let volumes = try #require(report["volumeDeltas"] as? [[String: Any]])
        #expect(volumes.first?["availableDeltaMinusEstimateBytes"] as? Int64 == -20)
    }

    @Test func knownZeroRetainedReferenceDoesNotTriggerWholeFootprintShortfall() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 100))
        before["spaceAccounting"] = accounting(estimate: 0)
        try JSONSerialization.data(withJSONObject: before).write(to: baseline)
        try ReclaimCheckpointStore.save(checkpoint(path: f.path("selected"), exists: false, available: 100), to: after)
        let report = try await ReclaimVerifier().verify(beforeFile: baseline.path, afterFile: after.path)
        #expect(report.reclaimConfidence != .low)
        #expect(!report.recommendations.contains { $0.contains("shared blocks") })
        let encoded = try object(report)
        let volumes = try #require(encoded["volumeDeltas"] as? [[String: Any]])
        #expect(volumes.first?["availableDeltaMinusEstimateBytes"] as? Int64 == 0)
    }

    @Test func checkpointRejectsInvalidAllocationFieldsAndOverflow() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json")
        for changes: [String: Any] in [["privateBytes": -1], ["privateBytes": Int64.max, "reclaimableSharedBytes": 1],
                                       ["footprintBytes": 99], ["estimatedImmediateReclaimBytes": -1],
                                       ["mayBeDelayedBySnapshots": true], ["unresolvedBytes": 1],
                                       ["privateBytes": 99], ["privateBytes": 99, "reclaimableSharedBytes": 1]] {
            var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 100))
            before["spaceAccounting"] = accounting().merging(changes) { _, new in new }
            try JSONSerialization.data(withJSONObject: before).write(to: baseline)
            #expect(throws: (any Error).self) { try ReclaimCheckpointStore.load(from: baseline) }
        }
    }

    @Test func partialOrLegacyScopeOmitsEstimateDifference() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        for includeAccounting in [true, false] {
            var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 100))
            if includeAccounting { before["spaceAccounting"] = accounting() }
            try JSONSerialization.data(withJSONObject: before).write(to: baseline)
            try ReclaimCheckpointStore.save(checkpoint(path: f.path("selected"), exists: includeAccounting, available: 110), to: after)
            let report = try object(await ReclaimVerifier().verify(beforeFile: baseline.path, afterFile: after.path))
            let volumes = try #require(report["volumeDeltas"] as? [[String: Any]])
            #expect(volumes.first?["availableDeltaMinusEstimateBytes"] == nil)
            #expect((report["baselineSpaceAccounting"] != nil) == includeAccounting)
        }
    }

    @Test func checkpointAccountsOnlyExplicitPathsAndCarriesReadingsIntoSavedSummary() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("selected", bytes: 8192)
        try f.write("protected", bytes: 131072)
        let volume = VolumeDiagnostic(mountPoint: "/data", fileSystemType: "apfs", availableBytes: 1000,
                                      usedBytes: 1000, localSnapshotStatus: .supported, snapshots: [], deletedOpenFileCount: 0)
        let verifier = ReclaimVerifier(volumeCollector: .init { paths in Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) }) })
        let checkpoint = await verifier.checkpoint(paths: [f.path("selected")], protect: [f.path("protected")])
        let document = try object(checkpoint)
        let selected = try #require(document["spaceAccounting"] as? [String: Any])
        let selectedBytes = try f.allocated("selected")
        #expect(selected["footprintBytes"] as? Int64 == selectedBytes)
        #expect(selected["safeFootprintBytes"] == nil)
        #expect(checkpoint.protectedFileCount == 1)
        let saved = try object(ReclaimCheckpointSavedDocument(checkpoint, file: f.path("checkpoint.json")))
        #expect(saved["spaceAccounting"] != nil)
    }

    @Test func zeroByteSelectionWithSnapshotRoundTripsAndVerifies() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("empty", bytes: 0)
        let volume = VolumeDiagnostic(mountPoint: "/data", fileSystemType: "apfs", availableBytes: 1000,
                                      usedBytes: 1000, localSnapshotStatus: .supported,
                                      snapshots: [.init(name: "fixture-snapshot")], deletedOpenFileCount: 0)
        let verifier = ReclaimVerifier(volumeCollector: .init { paths in Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) }) })
        let checkpoint = await verifier.checkpoint(paths: [f.path("empty")])
        let document = try object(checkpoint)
        let selected = try #require(document["spaceAccounting"] as? [String: Any])
        #expect(selected["estimatedImmediateReclaimBytes"] == nil)
        let baseline = f.root.appendingPathComponent("before.json")
        try ReclaimCheckpointStore.save(checkpoint, to: baseline)
        _ = try ReclaimCheckpointStore.load(from: baseline)
        try FileManager.default.removeItem(atPath: f.path("empty"))
        let report = try await verifier.verify(beforeFile: baseline.path)
        #expect(report.targetDeltas.first?.existsAfter == false)
        #expect(report.volumeDeltas.first?.availableDeltaBytes == 0)
    }

    @Test func knownZeroForSeveralRetainedClonesAllowsGroupDeduplication() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 100))
        var space = accounting(estimate: 0)
        space["retainedSharedBytes"] = 50
        before["spaceAccounting"] = space
        try JSONSerialization.data(withJSONObject: before).write(to: baseline)
        _ = try ReclaimCheckpointStore.load(from: baseline)
        try ReclaimCheckpointStore.save(checkpoint(path: f.path("selected"), exists: false, available: 100), to: after)
        let report = try object(await ReclaimVerifier().verify(beforeFile: baseline.path, afterFile: after.path))
        let volumes = try #require(report["volumeDeltas"] as? [[String: Any]])
        #expect(volumes.first?["availableDeltaMinusEstimateBytes"] as? Int64 == 0)
    }

    @Test func multiVolumeSelectionNeverInventsPerVolumeEstimateShares() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        var documents = [[String: Any]]()
        for exists in [true, false] {
            var document = try object(checkpoint(path: f.path("one"), exists: exists, available: exists ? 100 : 200))
            var targets = try #require(document["targets"] as? [[String: Any]])
            var other = targets[0]
            other["path"] = f.path("two")
            other["volumeMountPoint"] = "/other"
            targets.append(other)
            document["targets"] = targets
            document["totalFootprintBytes"] = exists ? 200 : 0
            var volumes = try #require(document["volumeDiagnostics"] as? [[String: Any]])
            var second = volumes[0]
            second["mountPoint"] = "/other"
            volumes.append(second)
            document["volumeDiagnostics"] = volumes
            if exists {
                var space = accounting(estimate: 200)
                space["footprintBytes"] = 200
                document["spaceAccounting"] = space
            }
            documents.append(document)
        }
        try JSONSerialization.data(withJSONObject: documents[0]).write(to: baseline)
        try JSONSerialization.data(withJSONObject: documents[1]).write(to: after)
        let report = try object(await ReclaimVerifier().verify(beforeFile: baseline.path, afterFile: after.path))
        let volumes = try #require(report["volumeDeltas"] as? [[String: Any]])
        #expect(volumes.count == 2 && volumes.allSatisfy { $0["availableDeltaMinusEstimateBytes"] == nil })
    }

    @Test func signedEstimateComparisonHandlesIntegerBoundaryAndOverflow() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let baseline = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        for available in [Int64(1), Int64.max] {
            var before = try object(checkpoint(path: f.path("selected"), exists: true, available: 1))
            var target = try #require((before["targets"] as? [[String: Any]])?.first)
            target["footprintBytes"] = Int64.max
            before["targets"] = [target]
            before["totalFootprintBytes"] = Int64.max
            var space = accounting(estimate: Int64.max)
            space["footprintBytes"] = Int64.max
            before["spaceAccounting"] = space
            var volume = try #require((before["volumeDiagnostics"] as? [[String: Any]])?.first)
            volume["availableBytes"] = available
            volume["usedBytes"] = 0
            before["volumeDiagnostics"] = [volume]
            try JSONSerialization.data(withJSONObject: before).write(to: baseline)
            try ReclaimCheckpointStore.save(checkpoint(path: f.path("selected"), exists: false, available: 0), to: after)
            let report = try await ReclaimVerifier().verify(beforeFile: baseline.path, afterFile: after.path)
            if available == 1 {
                #expect(report.volumeDeltas.first?.availableDeltaMinusEstimateBytes == Int64.min)
            } else {
                #expect(report.volumeDeltas.first?.availableDeltaMinusEstimateBytes == nil)
                #expect(!report.isComplete && report.warnings.contains { $0.contains("integer range") })
            }
        }
    }
}
