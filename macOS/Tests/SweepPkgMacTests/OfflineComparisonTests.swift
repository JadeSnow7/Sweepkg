import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

extension WorkspaceTests {
    @MainActor @Test func snapshotsKeepTheObservationTimeAndIncomparableScopes() async throws {
        let model = WorkspaceModel()
        model.load()
        await model.waitForRequest()
        model.pinBaseline()
        let snapshot = try #require(model.baseline)
        let files = try #require(model.data?.source.example)
        let scope = LocalScope(workspace: files.base)
        let empty = SnapshotDocument(scope: ["npm"], providers: [ProviderScanRecord(
            .notInstalled(providerID: "npm", displayName: "npm"))])
        let a = files.base.appending(path: "a.json")
        let b = files.base.appending(path: "b.json")
        try SnapshotStore.save(snapshot, to: a)
        try SnapshotStore.save(empty, to: b)
        defer { for file in [a, b] { try? FileManager.default.removeItem(at: file) } }
        let result = try await OfflineComparison.files([a, b], kind: .packages, role: "", scope: scope)
        guard case .packages(let value) = result else { Issue.record("Expected a package comparison"); return }
        let cli = SnapshotDiffer.compare(before: snapshot, after: empty, beforeFile: "a", afterFile: "b")
        #expect(value.diff.summary == cli.summary && value.diff.changes == cli.changes)
        #expect(value.diff.incomparable == cli.incomparable && !cli.incomparable.isEmpty)
        #expect(value.diff.before.generatedAt == model.graph?.report.document.generatedAt)
        #expect(value.graph?.nodes.allSatisfy { $0.diffState != .removed } == true)
        let role = try await OfflineComparison.files([a, b], kind: .role, role: "app", scope: scope)
        guard case .role(let comparison) = role else { Issue.record("Expected a role comparison"); return }
        #expect(comparison.role == "app" && comparison.pairs.count == 1)
        let refresh = try await OfflineComparison.current(before: snapshot, after: snapshot)
        guard case .packages(let unchanged) = refresh else { Issue.record("Expected current diff"); return }
        #expect(unchanged.diff.changes.isEmpty)
        model.load(.local(folder: nil, providers: []))
        await model.waitForRequest()
        #expect(model.baseline == nil && !model.isExample)
    }

    @Test func newlyBrokenProjectLinksRemainVisibleWhenProtectionPasses() async throws {
        let files = try SampleFiles()
        let scope = LocalScope(workspace: files.base)
        let first = files.base.appending(path: "before.json")
        let second = files.base.appending(path: "after.json")
        let link = files.project.appending(path: "new-link")
        defer { for file in [link, first, second] { try? FileManager.default.removeItem(at: file) } }
        let verifier = ReclaimVerifier(volumeCollector: WorkspaceSource.example(files).volumes)
        func capture(_ url: URL) async throws {
            let document = await verifier.checkpoint(paths: [files.file.path], protect: [files.protectedSource.path],
                                                     checkProjects: [files.project.path])
            try ReclaimCheckpointStore.save(document, to: url)
        }
        try await capture(first)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "absent")
        try await capture(second)
        try FileManager.default.removeItem(at: link) // The saved comparison must not consult the live link.
        let result = try await OfflineComparison.files([first, second], kind: .verify, role: "", scope: scope)
        guard case .verify(let report) = result else { Issue.record("Expected verification"); return }
        #expect(report.checkedProtection && report.integrity.passed)
        let project = try #require(report.affectedProjects.first)
        #expect(project.projectPath == files.project.path && project.brokenSymlinkCount == 1)
        #expect(project.sampleBrokenLinks.first?.linkPath == link.path)
        #expect(!report.recommendations.isEmpty && !report.report.executionAllowed)
        try files.checkPayload()
    }

    @Test func checkpointInputsAreBoundedAndNeverBecomeLiveTargets() async throws {
        let files = try SampleFiles()
        let source = WorkspaceSource.example(files)
        let scope = LocalScope(workspace: files.base)
        let first = files.base.appending(path: "1.json")
        let second = files.base.appending(path: "2.json")
        let link = files.base.appending(path: "link.json")
        let verifier = ReclaimVerifier(volumeCollector: source.volumes)
        let document = await verifier.checkpoint(paths: [files.file.path], protect: [files.protectedSource.path])
        try ReclaimCheckpointStore.save(document, to: first)
        try ReclaimCheckpointStore.save(document, to: second)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
        defer { for file in [link, first, second] { try? FileManager.default.removeItem(at: file) } }
        let result = try await OfflineComparison.files([first, second], kind: .verify, role: "", scope: scope)
        guard case .verify(let verification) = result else { Issue.record("Expected verification"); return }
        #expect(verification.integrity.passed && verification.footprintReducedBytes == 0)
        #expect(verification.report.executionAllowed == false)
        #expect(throws: (any Error).self) { try scope.readDocument(link) }
        #expect(throws: (any Error).self) { try scope.readDocument(files.file) }
        #expect(throws: (any Error).self) { try LocalScope(workspace: files.project).readDocument(first) }
        await #expect(throws: (any Error).self) {
            try await OfflineComparison.files([first, second], kind: .packages, role: "", scope: scope)
        }
        try files.checkPayload()
    }
}
