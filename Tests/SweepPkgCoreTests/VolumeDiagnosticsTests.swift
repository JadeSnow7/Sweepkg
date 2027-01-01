import Foundation
@testable import SweepPkgCore
import Testing

struct VolumeDiagnosticsTests {
    private let snapshot = LocalSnapshotInfo(name: "com.apple.TimeMachine.2026-12-14-112941.local")
    private let mount = "/System/Volumes/Data"

    @Test func snapshotNamesAndUTCDateRange() throws {
        let listing = """
        Snapshots for disk3s5 (3 found)
        |
        +-- AAAA
        |   Name:        com.apple.TimeMachine.2026-12-14-112941.local
        |   XID:         13378835
        |   Purgeable:   Yes
        +-- BBBB
        |   Name:        com.apple.os.update-ABC
        +-- CCCC
            Name:        com.apple.TimeMachine.2026-12-13-013000.local
        """
        let zone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let entries = try #require(SnapshotParser.parse(listing, timeZone: zone))
        #expect(entries.count == 3)
        #expect(entries[0].name == snapshot.name)
        #expect(entries[1].createdAt == nil)
        let volume = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                      snapshots: entries)
        #expect(volume.oldestSnapshotAt == "2026-12-12T17:30:00Z")
        #expect(volume.newestSnapshotAt == "2026-12-14T03:29:41Z")
        #expect(try JSONDecoder().decode(VolumeDiagnostic.self, from: SweepPkgJSON.encode(volume)) == volume)
        #expect(SnapshotParser.parse("No snapshots for disk3s5\n") == [])
        #expect(SnapshotParser.parse("Snapshots for disk /:\n") == [])
        let tmutil = "Snapshots for disk /:\n\(snapshot.name)\ncom.apple.os.update-ABC\n"
        #expect(SnapshotParser.parse(tmutil, timeZone: zone) == Array(entries.prefix(2)))
        #expect(SnapshotParser.parse("Snapshots for disk3s5 (2 found)\nName: one\n") == nil)
        #expect(SnapshotParser.parse("unexpected output") == nil)
    }

    @Test func incompleteCommandResultsNeverMeanZero() {
        func listing(_ reason: TerminationReason, truncated: Bool = false) -> [LocalSnapshotInfo]? {
            SnapshotParser.listing(.init(exitCode: 0, terminationStatus: 0, stdout: Data("No snapshots for disk3s5".utf8),
                                  stderr: Data(), stdoutTruncated: truncated, stderrTruncated: false,
                                  outputMayBeIncomplete: false, reason: reason))
        }
        #expect(listing(.exit) == [])
        #expect(listing(.timeout) == nil)
        #expect(listing(.exit, truncated: true) == nil)
    }

    @Test func deletedFilesCountOncePerDeviceAndInode() throws {
        let listing = "p100\0\nf1\0tREG\0D0x11\0i7\0\nf2\0tFIFO\0i8\0\np200\0\n"
            + "ftxt\0tREG\0D0x11\0i7\0\nf2\0tREG\0D0x11\0i8\0\nf3\0tREG\0D0x12\0i7\0\n"
        let entries = try #require(DeletedFileParser.parse(listing))
        #expect(entries == [17: [7, 8], 18: [7]])
        #expect(DeletedFileParser.parse("f1\0tREG\0D0x11\0\n") == nil)
    }

    private func account(_ volume: VolumeDiagnostic?, safe: Int64 = 80) -> SpaceAccounting {
        let collector = VolumeDiagnosticsCollector { _ in volume.map { ["/target": $0] } ?? [:] }
        return collector.inspect(paths: ["/target"], safePaths: safe > 0 ? ["/target"] : [])
            .accounting(footprintBytes: 120, safeFootprintBytes: safe)
    }

    @Test func unknownEstimatesAreOmittedAndRiskPriorityIsStable() throws {
        let snapshots = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                         snapshots: [snapshot], deletedOpenFileCount: 1)
        let failed = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .failed,
                                      deletedOpenFileCount: 2)
        let open = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                    snapshots: [], deletedOpenFileCount: 2)
        let warning = VolumeDiagnostic(mountPoint: "/", fileSystemType: "ext4", localSnapshotStatus: .unsupported,
                                       warnings: ["Cannot verify deleted open files on /"])
        for (volume, confidence) in [(snapshots, ReclaimConfidence.low), (failed, .unknown), (open, .low), (warning, .unknown)] {
            let space = account(volume)
            #expect(space.footprintBytes == 120 && space.safeFootprintBytes == 80)
            #expect(space.estimatedImmediateReclaimBytes == nil && space.reclaimConfidence == confidence)
            #expect(space.mayBeDelayedBySnapshots == (volume == snapshots))
            #expect(space.confidenceReasons.first?.contains(volume.mountPoint) == true)
            let data = try SweepPkgJSON.encode(space)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["estimatedImmediateReclaimBytes"] == nil)
            #expect(try JSONDecoder().decode(SpaceAccounting.self, from: data) == space)
        }
        #expect(account(nil).reclaimConfidence == .unknown)
        #expect(account(nil).estimatedImmediateReclaimBytes == nil)
        #expect(account(snapshots).confidenceReasons.first?.contains("1 APFS local snapshot") == true)
        #expect(account(open).confidenceReasons.first?.contains("deleted") == true)
        let empty = account(snapshots, safe: 0)
        #expect(empty.estimatedImmediateReclaimBytes == 0 && empty.mayBeDelayedBySnapshots)
        #expect(empty.reclaimConfidence == .high && empty.confidenceReasons.first == "No allocated bytes selected")
        #expect(account(nil, safe: 0).confidenceReasons == ["No allocated bytes selected"])
    }

    @Test func onlyVolumesHoldingSafeBytesAffectAnEstimate() {
        let apfs = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                    snapshots: [], deletedOpenFileCount: 0)
        let ext = VolumeDiagnostic(mountPoint: "/", fileSystemType: "ext4", localSnapshotStatus: .unsupported,
                                   deletedOpenFileCount: 0)
        let other = VolumeDiagnostic(mountPoint: "/Volumes/Other", fileSystemType: "apfs",
                                     localSnapshotStatus: .supported, snapshots: [snapshot])
        let collector = VolumeDiagnosticsCollector { _ in ["a": apfs, "b": ext, "c": other, "alias": apfs] }
        let paths = ["c", "a", "b", "alias", "b"]
        #expect(collector.collect(paths: paths) == [ext, apfs, other])
        func space(_ safe: [String?]) -> SpaceAccounting {
            collector.inspect(paths: paths, safePaths: safe).accounting(footprintBytes: 120, safeFootprintBytes: 80)
        }
        #expect(space(["b"]).reclaimConfidence == .unknown && space(["b"]).estimatedImmediateReclaimBytes == nil)
        let mixed = space(["a", "b"])
        #expect(mixed.reclaimConfidence == .unknown && mixed.estimatedImmediateReclaimBytes == nil)
        #expect(!mixed.mayBeDelayedBySnapshots && mixed.confidenceReasons.first?.contains("evidence") == true)
        #expect(space(["a", nil]).reclaimConfidence == .unknown)
        #expect(space(["b", "missing"]).reclaimConfidence == .unknown)
        #expect(space(["missing", "c"]).reclaimConfidence == .low)
    }

    @Test func allocationEvidenceGatesImmediateEstimatesAndUnknownDeletedFiles() {
        let noDelays = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                        snapshots: [], deletedOpenFileCount: 0)
        let unknownOpenFiles = VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported,
                                               snapshots: [])
        let allocation = SharedSpaceEstimate(privateBytes: 30, retainedSharedBytes: 50, footprintBytes: 80)
        func accounting(_ volume: VolumeDiagnostic, reasons: [String] = []) -> SpaceAccounting {
            VolumeDiagnosticsCollector { _ in ["/target": volume] }
                .inspect(paths: ["/target"], safePaths: ["/target"])
                .accounting(footprintBytes: 120, safeFootprintBytes: 80, allocation: allocation, allocationReasons: reasons)
        }
        let measured = accounting(noDelays)
        #expect(measured.estimatedImmediateReclaimBytes == 30)
        #expect(measured.privateBytes == 30 && measured.retainedSharedBytes == 50 && measured.unresolvedBytes == 0)
        #expect(accounting(unknownOpenFiles).estimatedImmediateReclaimBytes == nil)
        #expect(accounting(noDelays, reasons: ["Measurement changed"]).estimatedImmediateReclaimBytes == nil)
    }

    @Test func systemProbeResolvesTargetVolumeAndDeduplicatesAliases() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let volumes = VolumeDiagnosticsCollector.system.collect(paths: [root.path, link.path, root.path])
        #expect(volumes.count == 1)
        let volume = try #require(volumes.first)
        #expect(volume.mountPoint.hasPrefix("/") && volume.fileSystemType != nil)
        #expect(try #require(volume.totalBytes) > 0)
        #expect(try #require(volume.availableBytes) >= 0)
        #expect(try #require(volume.usedBytes) >= 0)
        #if os(Linux)
        #expect(volume.localSnapshotStatus == .unsupported && volume.localSnapshotCount == nil)
        #else
        if volume.fileSystemType == "apfs" {
            #expect(volume.localSnapshotStatus == .supported || !volume.warnings.isEmpty)
        }
        #endif
    }
}
