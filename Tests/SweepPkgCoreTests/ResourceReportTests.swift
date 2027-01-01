import Foundation
@testable import SweepPkgCore
import Testing

struct ResourceReportTests {
    private let volumes = VolumeDiagnosticsCollector { paths in
        Dictionary(uniqueKeysWithValues: paths.map {
            ($0, VolumeDiagnostic(mountPoint: "/", fileSystemType: "apfs", localSnapshotStatus: .supported,
                                  snapshots: [], deletedOpenFileCount: 0))
        })
    }

    @Test func inMemoryAndSavedCheckpointComparisonsShareEvidence() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("only-example.bin")
        try f.write("keep.swift")
        let path = f.root.appendingPathComponent("only-example.bin")
        let keep = f.root.appendingPathComponent("keep.swift")
        let verifier = ReclaimVerifier(volumeCollector: volumes)
        let before = await verifier.checkpoint(paths: [path.path], protect: [keep.path])
        try FileManager.default.removeItem(at: path)
        let after = await verifier.checkpoint(paths: [path.path], protect: [keep.path])
        try FileManager.default.removeItem(at: keep)
        let memory = try await verifier.compare(before: before, after: after)
        let start = f.root.appendingPathComponent("start.json")
        let end = f.root.appendingPathComponent("end.json")
        try ReclaimCheckpointStore.save(before, to: start)
        try ReclaimCheckpointStore.save(after, to: end)
        let saved = try await verifier.compare(before: start.path, after: end.path)
        #expect(memory.document.integrity.passed && !memory.executionAllowed)
        #expect(memory.coverage == saved.coverage && memory.phase == .verification)
        #expect(memory.document.targetDeltas.map(\.id) == saved.document.targetDeltas.map(\.id))
        #expect(memory.document.footprintReducedBytes == saved.document.footprintReducedBytes)
        #expect(memory.document.volumeDeltas.map(\.availableDeltaBytes) == saved.document.volumeDeltas.map(\.availableDeltaBytes))
        let other = await verifier.checkpoint(paths: [keep.path])
        await #expect(throws: (any Error).self) {
            _ = try await verifier.compare(before: before, after: other)
        }
    }

    @Test func rowKeysAreDistinctAndPathsAreSharedAcrossReports() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("src.swift")
        try f.write("README")
        try f.write(".pytest_cache/entry")
        try f.write("other")
        let inspector = ProjectSpaceInspector()
        let inventory = try inspector.inventory(root: f.root.path)
        let rows = try #require(inventory.document.resources)
        #expect(Set(rows.map(\.id)).count == rows.count)
        let group = rows.filter { $0.source == f.root.path }
        #expect(group.count >= 2 && Set(group.map(\.resourceID)).count == 1)
        let entry = try #require(rows.first { $0.category == "cache" })
        let disk = DiskTreeAnalyzer(homeDirectory: f.root.path, processChecker: .init { _ in [:] },
                                    volumeCollector: volumes, pnpmVersion: { nil })
        let full = try disk.report(root: f.root.path, minPercent: 0)
        #expect(full.document.root.children?.first { $0.path == entry.source }?.id == entry.resourceID)
        let folded = try disk.report(root: f.root.path, topChildren: 1, minPercent: 0).document.root
        let other = try #require(folded.children?.first { $0.isCollapsedOther == true })
        #expect(other.path == folded.path && other.id != folded.id)
        #expect(other.id == ResourceIdentity.foldedChildren(of: folded.path))
        let preview = try ReclaimPlanner(volumeCollector: volumes, activity: { _ in .init(paths: [], gaps: []) })
            .preview(roots: [f.root.path], volume: f.root.path, goalBytes: 1, protect: [entry.source])
        let match = try #require(preview.document.plans.first?.excluded?.first { $0.path == entry.source })
        #expect(match.resourceID == entry.resourceID && match.id == match.path)
        #expect(match.grade == "protected" && match.reasonCodes.contains("user_protected"))
        #expect(!preview.executionAllowed && !preview.document.executionAllowed && preview.phase == .preview)
        let again = try inspector.inventory(root: f.root.path + "/.")
        #expect(again.document.resources?.map(\.id) == rows.map(\.id))
    }

    @Test func keysDoNotCoalesceSeparatorOrUnicodeVariants() {
        #expect(ResourceIdentity.group(project: "a:b", worktree: nil, category: "c", source: "/d")
            != ResourceIdentity.group(project: "a", worktree: "b", category: "c", source: "/d"))
        #expect(ResourceIdentity.group(project: "", worktree: nil, category: "c", source: "/d")
            != ResourceIdentity.group(project: nil, worktree: "", category: "c", source: "/d"))
        #expect(ResourceIdentity.path("/café") != ResourceIdentity.path("/cafe\u{301}"))
        #expect(ResourceIdentity.path("/x") != ResourceIdentity.foldedChildren(of: "/x"))
    }

    @Test func oldAndSuppliedMeasurementKeysAlwaysResolveFromTheObservedPath() throws {
        var raw: [String: Any] = ["path": "/synthetic/t", "exists": true, "footprintBytes": 27,
                                  "fileCount": 1, "isComplete": true]
        let expected = ResourceIdentity.path("/synthetic/t")
        for supplied in [false, true] {
            if supplied { raw["resourceID"] = ResourceIdentity.path("/synthetic/other") }
            let data = try JSONSerialization.data(withJSONObject: raw)
            let item = try JSONDecoder().decode(CheckpointPathMeasurement.self, from: data)
            #expect(item.id == expected)
            let encoded = try JSONSerialization.jsonObject(with: SweepPkgJSON.encode(item)) as? [String: Any]
            #expect(encoded?["resourceID"] as? String == expected)
            #expect(encoded?["volumeMountPoint"] == nil)
        }
    }

    @Test func partialCoverageKeepsEvidenceAndUnavailabilityNeverMeansZero() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("ok.swift")
        try f.link("external", to: "missing")
        let inventory = try ProjectSpaceInspector().inventory(root: f.root.path)
        #expect(inventory.coverage == .partial && !inventory.executionAllowed)
        #expect(inventory.gaps.contains { $0.code == "directory_link_skipped" })
        #expect(inventory.document.spaceAccounting.footprintBytes > 0)
        let absent = try ProjectSpaceInspector().inventory(root: f.path("missing"))
        #expect(absent.coverage == .unavailable && !absent.gaps.isEmpty)
        let estimate = try ReclaimEstimator(volumeCollector: volumes).report(paths: [f.path("missing")])
        #expect(estimate.coverage == .unavailable && !estimate.gaps.isEmpty)
        #expect(throws: ProjectInspectionError.self) { try ReclaimEstimator().report(paths: []) }
        #expect(throws: ProjectInspectionError.self) { try DiskTreeAnalyzer().report(root: "", topChildren: 0) }
    }

    @Test func explicitDiskSubtreesNeverProbeAnEnclosingCacheOrAssumeItsSafety() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let disk = DiskTreeAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: .init { paths in
            #expect(paths.isEmpty, "The owning cache was outside the selected subtree")
            return [:]
        }, volumeCollector: volumes, pnpmVersion: {
            Issue.record("The parent pnpm store was outside the requested subtree")
            return 11
        })
        for unit in [".npm/_npx/key", ".local/share/pnpm/store/v11", ".gradle/.tmp", ".npm/_cacache"] {
            try f.write(unit + "/part/visible")
            try f.write(unit + "/sibling/outside")
            let report = try disk.report(root: f.path(unit + "/part"))
            #expect(report.coverage == .partial)
            #expect(report.document.root.category == .packageCache)
            #expect(report.document.root.safety == .caution)
            #expect(report.document.summary.fileCount == 1 && report.document.summary.reclaimableBytes == 0)
            #expect(!report.gaps.isEmpty && report.gaps.allSatisfy { !$0.reason.contains("sibling") })
        }
    }

    @Test func explicitArtifactScopeWorksWithoutListingItsParent() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("parent/package.json")
        try f.write("parent/node_modules/fixture/index.js")
        let parent = f.path("parent")
        try FileManager.default.setAttributes([.posixPermissions: 0o111], ofItemAtPath: parent)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent) }
        let disk = DiskTreeAnalyzer(homeDirectory: f.root.path, processChecker: .init { _ in [:] },
                                    volumeCollector: volumes, pnpmVersion: { nil })
        let report = try disk.report(root: f.path("parent/node_modules"))
        #expect(report.coverage == .partial)
        #expect(report.document.summary.fileCount == 1 && report.document.summary.reclaimableBytes == 0)
        #expect(report.gaps.contains { $0.reason.contains("parent project") })
    }

    @Test func providerFailuresAndIncompleteEnvironmentsAreObservable() async throws {
        let env = EnvironmentScanResult(id: "env", label: "test", kind: .custom, executablePath: "/fixture",
                                        status: .ok, warning: "fixture warning", isComplete: false)
        let package = Package(name: "one", version: "1", providerID: "cargo", instanceId: "test")
        let ok = PackageScanResult(providerID: "cargo", displayName: "cargo", status: .ok,
                                   packages: [package], environments: [env])
        let failed = PackageScanResult.failed(providerID: "pip", displayName: "pip", error: "fixture failure")
        let analyzer = PackageGraphAnalyzer()
        let report = try await analyzer.report(results: [failed, ok], includeSizes: false)
        #expect(report.coverage == .partial && ok.hasIncompleteScan && failed.hasIncompleteScan)
        #expect(report.document.nodes.map(\.id) == ["test"] && report.document.nodes[0].ownBytes == nil)
        #expect(report.gaps.map(\.subject) == ["cargo/env", "pip"])
        let missing = PackageScanResult.notInstalled(providerID: "gem", displayName: "gem")
        #expect(!missing.hasIncompleteScan)
        let empty = try await analyzer.report(results: [], includeSizes: false)
        #expect(empty.coverage == .unavailable && empty.gaps.map(\.code) == ["no_provider_results"])
        let unavailable = try await analyzer.report(results: [failed, missing], includeSizes: false)
        #expect(unavailable.coverage == .unavailable && unavailable.gaps.count == 2)
    }

    @Test func anUnmeasuredPackageDiffersFromAnExplicitlySkippedSize() async throws {
        let instance = Package(name: "no-executable", version: "1", providerID: "cargo", instanceId: "fixture-id")
        let result = PackageScanResult(providerID: "cargo", displayName: "Cargo", status: .ok, packages: [instance])
        let analyzer = PackageGraphAnalyzer()
        let skipped = try await analyzer.report(results: [result], includeSizes: false)
        #expect(skipped.coverage == .complete && skipped.gaps.isEmpty)
        let requested = try await analyzer.report(results: [result], includeSizes: true)
        #expect(requested.coverage == .partial)
        #expect(requested.gaps.map(\.code) == ["package_size_unavailable"])
        #expect(requested.gaps.first?.subject == "fixture-id")
        #expect(requested.document.nodes.first?.ownBytes == nil)
        #expect(requested.document.summary.nodeCount == skipped.document.summary.nodeCount)
    }

    @Test func cancelledWorkDoesNotStartObservationOrReturnAPlan() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try ProjectSpaceInspector().inventory(root: "/absent") }
            #expect(throws: CancellationError.self) { try DiskTreeAnalyzer().report(root: "/absent") }
            #expect(throws: CancellationError.self) { try ReclaimPlanner().preview(roots: ["/absent"], volume: "/", goalBytes: 1) }
            #expect(throws: CancellationError.self) { try ReclaimEstimator().report(paths: ["/absent"]) }
            await #expect(throws: CancellationError.self) { try await PackageGraphAnalyzer().report(results: []) }
            await #expect(throws: CancellationError.self) { try await ReclaimVerifier().compare(before: "/absent", after: "/absent") }
        }
        await task.value
    }
}
