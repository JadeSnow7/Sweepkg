import Foundation
@testable import SweepPkgCore
import Testing

private actor WaitRecorder {
    var intervals = [Int]()
    func record(_ seconds: Int) { intervals.append(seconds) }
}

private struct TruncatedGit: CommandRunning {
    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
        #expect(arguments == ["-C", "/repo", "for-each-ref", "--format=%(refname:short)%00%(objectname)", "refs/heads"])
        #expect(environment["GIT_OPTIONAL_LOCKS"] == "0")
        return .init(exitCode: 0, terminationStatus: 0, stdout: Data(), stderr: Data(),
                     stdoutTruncated: true, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
    }
}

struct ReclaimVerificationTests {
    private func temporaryDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root.resolvingSymlinksInPath()
    }

    private func collector(available: Int64 = 100, snapshots: [LocalSnapshotInfo]? = [], deleted: Int = 0) -> VolumeDiagnosticsCollector {
        .init { paths in
            let volume = VolumeDiagnostic(mountPoint: "/data", fileSystemType: "apfs", availableBytes: available,
                                          usedBytes: 1000 - available, vmVolumeUsedBytes: available / 2,
                                          localSnapshotStatus: snapshots == nil ? .failed : .supported,
                                          snapshots: snapshots, deletedOpenFileCount: deleted)
            return Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) })
        }
    }

    @Test func largeProtectedFileAndRootSymlink() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("large")
        let data = Data(repeating: 97, count: 300019)
        try data.write(to: file)
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let checkpoint = await ReclaimVerifier().checkpoint(protect: [link.path + "/", file.path])
        let entries = checkpoint.protectedTargets.flatMap(\.entries)
        #expect(entries.map(\.entryType) == [.symlink, .file])
        #expect(entries.first?.symlinkTarget == root.path)
        let expected = "085b8295fe18da1b0f5d515602f49d19c650c60a4511728518f51b2a82fead62"
        #expect(entries.last?.sha256 == expected)
        var chunks = [data.prefix(13), data.dropFirst(13)].makeIterator()
        let digest = PureSwiftSHA256.hash { chunks.next() }
        #expect(digest.map { String(format: "%02x", $0) }.joined() == expected)
    }

    @Test func checkpointRoundTripAndStrictInput() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("protected")
        try Data("abc".utf8).write(to: file)
        let url = root.appendingPathComponent("before.json")
        let verifier = ReclaimVerifier(volumeCollector: collector())
        let doc = await verifier.checkpoint(paths: [file.path], protect: [file.path])
        try ReclaimCheckpointStore.save(doc, to: url)
        let read = try ReclaimCheckpointStore.load(from: url)
        #expect(try SweepPkgJSON.encode(doc) == SweepPkgJSON.encode(read))
        #expect(read.schemaVersion == 2 && read.kind == "reclaim_checkpoint")
        let entry = try #require(read.protectedTargets.first?.entries.first)
        #expect(entry.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(entry.relativePath == "." && entry.sizeBytes == 3 && entry.entryType == .file)
        for (text, detail) in [(#"{"schemaVersion":2,"kind":"reclaim_checkpoint_saved"}"#, "reclaim_checkpoint"),
                               (#"{"schemaVersion":3,"kind":"reclaim_checkpoint"}"#, "schema version"),
                               ("{bad json", "Invalid checkpoint JSON")] {
            try Data(text.utf8).write(to: url)
            do {
                _ = try ReclaimCheckpointStore.load(from: url)
                Issue.record("Invalid checkpoint was accepted")
            } catch { #expect(error.localizedDescription.contains(detail)) }
        }
    }

    @Test func overlappingTargetsAndOfflineComparisonNeverRescan() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("parent")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        let child = parent.appendingPathComponent("child")
        try Data(repeating: 13, count: 65536).write(to: child)
        let link = root.appendingPathComponent("hardlink")
        try FileManager.default.linkItem(at: child, to: link)
        let paths = [parent.path, child.path, link.path, child.path]
        let before = root.appendingPathComponent("before.json"), after = root.appendingPathComponent("after.json")
        let baseline = await ReclaimVerifier(volumeCollector: collector()).checkpoint(paths: paths)
        #expect(baseline.targets.count == 3 && baseline.volumeDiagnostics.count == 1)
        #expect(baseline.totalFootprintBytes == DiskFootprint.bytes(at: parent.path))
        try ReclaimCheckpointStore.save(baseline, to: before)
        try FileManager.default.removeItem(at: parent)
        try FileManager.default.removeItem(at: link)
        let recorder = WaitRecorder()
        let verifier = ReclaimVerifier(volumeCollector: collector(available: 150), now: { Date(timeIntervalSince1970: 0) },
                                       sleep: { await recorder.record($0) })
        try await ReclaimCheckpointStore.save(verifier.checkpoint(paths: paths), to: after)
        let live = try await verifier.verify(beforeFile: before.path, wait: [30, 15])
        #expect(live.isComplete && live.integrity.passed && live.afterFile == nil)
        #expect(live.footprintReducedBytes == baseline.totalFootprintBytes && live.footprintDeltaBytes < 0)
        #expect(live.targetDeltas.allSatisfy { !$0.existsAfter && $0.isComplete })
        #expect(await recorder.intervals == [30, 15])
        let volume = try #require(live.volumeDeltas.first)
        #expect(volume.usedDeltaBytes == -50 && volume.vmUsedDeltaBytes == 25 && volume.availableDeltaBytes == 50)
        #expect(volume.samplingPoints?.map(\.elapsedSeconds) == [0, 30, 45])
        #expect(volume.samplingPoints?.last?.availableDeltaFromBeforeBytes == 50)
        #expect(volume.samplingPoints?.last?.timestamp == "1970-01-01T00:00:00Z")
        let offline = ReclaimVerifier(volumeCollector: .init { _ in Issue.record("Unexpected live probe"); return [:] })
        let report = try await offline.verify(beforeFile: before.path, afterFile: after.path)
        #expect(report.footprintDeltaBytes == live.footprintDeltaBytes && report.afterFile == after.path)
        #expect(report.volumeDeltas.first?.samplingPoints == nil)
    }

    @Test func largeFootprintDropWithSnapshotsOpenFilesOrFailedProbe() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("before.json")
        let target = root.appendingPathComponent("removed").path
        let gib: Int64 = 1 << 30
        let document = ReclaimCheckpointDocument(schemaVersion: 2, kind: "reclaim_checkpoint", generatedAt: SweepPkgJSON.timestamp(),
            tool: ToolInfo(), targets: [.init(path: target, exists: true, footprintBytes: 4 * gib, fileCount: 1,
                                              isComplete: true, volumeMountPoint: "/data")],
            totalFootprintBytes: 4 * gib, volumeDiagnostics: collector().collect(paths: [target]),
            protectedTargets: [], repositories: [], projectBaselines: nil, warnings: [])
        try ReclaimCheckpointStore.save(document, to: url)
        for free: Int64 in [50, 100, 150] {
            let verifier = ReclaimVerifier(volumeCollector: collector(available: free, snapshots: [.init(name: "snapshot")]))
            let report = try await verifier.verify(beforeFile: url.path)
            #expect(report.footprintReducedBytes == 4 * gib && report.reclaimConfidence == .low)
            #expect(report.volumeDeltas.first?.snapshotsAfterCount == 1)
            #expect(report.recommendations.contains { $0.contains("local snapshots") && $0.contains("pause") })
        }
        let deleted = try await ReclaimVerifier(volumeCollector: collector(deleted: 2)).verify(beforeFile: url.path)
        #expect(deleted.reclaimConfidence == .low && deleted.recommendations.contains { $0.contains("deleted") })
        let failed = try await ReclaimVerifier(volumeCollector: collector(snapshots: nil)).verify(beforeFile: url.path)
        #expect(!failed.isComplete && failed.reclaimConfidence == .unknown && failed.recommendations.contains { $0.contains("snapshot status") })
    }

    @Test func protectedEntriesAndBranches() async throws {
        let fixture = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await fixture.run("branch", "remove-me")
        let manager = FileManager.default
        let root = fixture.root.appendingPathComponent("protected")
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        for name in ["content", "mode", "remove"] { try Data("abc".utf8).write(to: root.appendingPathComponent(name)) }
        let link = root.appendingPathComponent("link")
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: fixture.repo.path)
        let verifier = ReclaimVerifier(volumeCollector: collector())
        let url = fixture.root.appendingPathComponent("before.json")
        let baseline = await verifier.checkpoint(protect: [root.path], repos: [fixture.repo.path])
        #expect(baseline.protectedTargets.first?.entries.map(\.relativePath) == [".", "content", "link", "mode", "remove"])
        #expect(baseline.repositories.first?.branches.map(\.name) == ["main", "remove-me"])
        try ReclaimCheckpointStore.save(baseline, to: url)
        let initial = try await verifier.verify(beforeFile: url.path)
        #expect(initial.integrity.passed && initial.integrity.checkedBranchCount == 2)
        try Data().write(to: root.appendingPathComponent("add"))
        let added = try await verifier.verify(beforeFile: url.path)
        #expect(added.integrity.passed && added.integrity.addedProtectedPaths == [root.path + "/add"])
        try manager.removeItem(at: root.appendingPathComponent("remove"))
        try Data("xyz".utf8).write(to: root.appendingPathComponent("content"))
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path + "/mode")
        try manager.removeItem(at: link)
        try manager.createSymbolicLink(atPath: link.path, withDestinationPath: "missing")
        try await fixture.run("branch", "-d", "remove-me")
        try await fixture.run("commit", "--allow-empty", "-m", "move main")
        let report = try await verifier.verify(beforeFile: url.path).integrity
        #expect(!report.passed && report.warnings.isEmpty)
        #expect(report.modifiedProtectedPaths == ["content", "link", "mode"].map { root.path + "/" + $0 })
        #expect(report.missingProtectedPaths == [root.path + "/remove"])
        #expect(report.changedBranches.map(\.name) == ["main"] && report.missingBranches.map(\.name) == ["remove-me"])
    }

    @Test func incompleteChecksFailClosed() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("before.json")
        let verifier = ReclaimVerifier(volumeCollector: collector(), runner: TruncatedGit())
        let baseline = await verifier.checkpoint(protect: [root.path + "/missing"], repos: ["/repo"])
        #expect(baseline.repositories.first?.isComplete == false)
        try ReclaimCheckpointStore.save(baseline, to: url)
        let report = try await verifier.verify(beforeFile: url.path)
        #expect(!report.isComplete && !report.integrity.passed)
        #expect(report.integrity.warnings.count == 2)
    }
}
