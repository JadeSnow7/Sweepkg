import Foundation
@testable import SweepPkgCore
import Testing
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct SharedSpaceIndexTests {
    private func record(_ ino: UInt64, device: UInt64 = 1, links: UInt64 = 1, allocated: Int64 = 8192,
                        privateBytes: Int64? = 8192, clone: UInt64? = nil, references: UInt32? = nil,
                        full: Bool = false, mapping: Bool = true, linkID: UInt64? = nil,
                        stable: Bool = true, unsupported: Bool = false) -> FileAllocationEvidence {
        var info = stat()
        info.st_dev = dev_t(truncatingIfNeeded: device)
        info.st_ino = ino_t(truncatingIfNeeded: ino)
        return .init(identity: .init(info), allocatedBytes: allocated, privateBytes: privateBytes,
              linkCount: links, linkID: linkID, cloneID: clone, cloneReferenceCount: references,
              mayShareBlocks: full || clone != nil, sharesAllBlocks: full, cloneMappingSupported: mapping,
              isStable: stable, reason: nil, privateAllocationUnsupported: unsupported)
    }

    @Test func hardlinksRequireEveryDistinctNameAndDoNotCountDuplicateSelections() {
        let file = record(10, links: 3)
        var index = SharedSpaceIndex()
        index.record(path: "/a", evidence: file)
        index.record(path: "/a", evidence: file)
        index.record(path: "/b", evidence: file)
        let retained = index.estimate()
        #expect(retained.footprintBytes == 8192 && retained.retainedSharedBytes == 8192)
        #expect(retained.privateBytes == 0 && retained.isComplete)
        index.record(path: "/c", evidence: file)
        let all = index.estimate()
        #expect(all.footprintBytes == 8192 && all.privateBytes == 8192 && all.isComplete)
    }

    @Test func cloneAndHardlinkReferencesAreResolvedInTwoStages() {
        let first = record(10, links: 2, privateBytes: 0, clone: 42, references: 2, full: true)
        let second = record(11, privateBytes: 0, clone: 42, references: 2, full: true)
        var index = SharedSpaceIndex()
        index.record(path: "/cache/a", evidence: first)
        index.record(path: "/venv/b", evidence: second)
        let partial = index.estimate()
        #expect(partial.retainedSharedBytes == 8192 && partial.reclaimableSharedBytes == 0)
        index.record(path: "/kept/a", evidence: first)
        let all = index.estimate()
        #expect(all.reclaimableSharedBytes == 8192 && all.retainedSharedBytes == 0)
        // A full-clone count does not reveal a third, partially modified clone.
        #expect(!all.isComplete && all.reasons.contains { $0.contains("partial") })
    }

    @Test func incompleteOrConflictingCloneEvidenceNeverBecomesAnExactEstimate() {
        let cases: [(FileAllocationEvidence, FileAllocationEvidence)] = [
            (record(10, privateBytes: 0, clone: 42, references: 2, full: true, mapping: false),
             record(11, privateBytes: 0, clone: 42, references: 2, full: true, mapping: false)),
            (record(10, privateBytes: 0, clone: 42, references: 2, full: true),
             record(11, privateBytes: 0, clone: 42, references: 3, full: true)),
            (record(10, privateBytes: nil, clone: 42, references: nil, full: true),
             record(11, privateBytes: nil, clone: 42, references: nil, full: true)),
        ]
        for (first, second) in cases {
            var index = SharedSpaceIndex()
            index.record(path: "/a", evidence: first)
            index.record(path: "/b", evidence: second)
            let estimate = index.estimate()
            #expect(!estimate.isComplete && estimate.reclaimableSharedBytes == 0 && estimate.unresolvedBytes > 0)
        }
    }

    @Test func contradictoryFullCloneAttributesCannotSupplyPrivateOrSharedReclaim() {
        let cases = [
            record(10, privateBytes: 0, references: 2, full: true),
            record(10, privateBytes: 0, clone: 42, references: 1, full: true),
            record(10, clone: 42, references: 2, full: true),
        ]
        for evidence in cases {
            var index = SharedSpaceIndex()
            index.record(path: "/a", evidence: evidence)
            let estimate = index.estimate()
            #expect(estimate.privateBytes == 0 && estimate.reclaimableSharedBytes == 0)
            #expect(estimate.unresolvedBytes == 8192 && !estimate.isComplete)
        }
    }

    @Test func partialSharingUsesKnownPrivateBytesAndKeepsTheRemainderUnresolved() {
        var index = SharedSpaceIndex()
        index.record(path: "/partial", evidence: record(10, privateBytes: 2048, clone: 10))
        let estimate = index.estimate()
        #expect(estimate.privateBytes == 2048 && estimate.unresolvedBytes == 6144)
        #expect(!estimate.isComplete && estimate.reclaimableSharedBytes == 0)
    }

    @Test func deviceIdentityAndLinkIdentityPreventFalseGrouping() {
        var index = SharedSpaceIndex()
        index.record(path: "/a", evidence: record(10, device: 1, links: 2, linkID: 1))
        index.record(path: "/alias/a", evidence: record(10, device: 1, links: 2, linkID: 1))
        index.record(path: "/other/a", evidence: record(10, device: 2))
        let estimate = index.estimate()
        #expect(estimate.footprintBytes == 16384 && estimate.privateBytes == 8192)
        #expect(estimate.retainedSharedBytes == 8192)
        var clones = SharedSpaceIndex()
        for device: UInt64 in [1, 2] {
            clones.record(path: "/disk\(device)/a", evidence:
                record(10, device: device, privateBytes: 0, clone: 42, references: 2, full: true))
        }
        #expect(clones.estimate().reclaimableSharedBytes == 0 && clones.estimate().retainedSharedBytes == 16384)
    }

    @Test func distinctHardlinkIDsCompleteTheSelection() {
        var index = SharedSpaceIndex()
        index.record(path: "/a", evidence: record(10, links: 2, linkID: 100))
        index.record(path: "/b", evidence: record(10, links: 2, linkID: 101))
        #expect(index.estimate().privateBytes == 8192 && index.estimate().isComplete)
    }

    @Test func changedEvidenceAndUnavailableAttributesRemainUnknown() {
        var index = SharedSpaceIndex()
        index.record(path: "/a", evidence: record(10))
        index.record(path: "/a", evidence: record(10, allocated: 16384, privateBytes: 16384))
        index.record(path: "/b", evidence: record(11, privateBytes: nil))
        let estimate = index.estimate()
        #expect(!estimate.isComplete && estimate.privateBytes == 0 && estimate.unresolvedBytes > 0)
    }

    @Test func directoriesWithMultipleLinksAreNotClassifiedAsRetainedFiles() {
        var directory = record(10, links: 4, privateBytes: nil)
        directory.isRegular = false
        directory.isDirectory = true
        var index = SharedSpaceIndex()
        index.record(path: "/directory", evidence: directory)
        #expect(index.estimate().retainedSharedBytes == 0)
        #expect(index.estimate().unresolvedBytes == 8192 && !index.estimate().isComplete)
        #expect(!index.estimate().hasAllocationGap && !index.estimate().reasons.isEmpty)
    }

    @Test func fileUncertaintyStillRequiresAnAllocationGap() {
        let cases = [
            [record(10, privateBytes: nil)],
            [record(10), record(10, allocated: 16384, privateBytes: 16384)],
            [record(10, links: 2, linkID: 100), record(10, links: 3, linkID: 101)],
            [record(10, privateBytes: 0, clone: 42, references: 2, full: true),
             record(11, privateBytes: 0, clone: 42, references: 2, full: true)],
        ]
        for files in cases {
            var index = SharedSpaceIndex()
            for (offset, file) in files.enumerated() { index.record(path: "/\(offset)", evidence: file) }
            #expect(index.estimate().hasAllocationGap && !index.estimate().isComplete)
            #expect(!index.estimate().reasons.isEmpty)
        }
        var special = record(10, privateBytes: nil)
        special.isRegular = false
        var index = SharedSpaceIndex()
        index.record(path: "/special", evidence: special)
        #expect(index.estimate().hasAllocationGap && index.estimate().unresolvedBytes == 8192)
    }

    @Test func unsupportedPrivateAllocationSeparatesStableOccupancyFromReclaimConfidence() {
        for stable in [true, false] {
            var index = SharedSpaceIndex()
            index.record(path: "/file", evidence: record(10, privateBytes: nil, stable: stable, unsupported: true))
            let estimate = index.estimate()
            #expect(estimate.hasAllocationGap == !stable)
            #expect(!estimate.isComplete && estimate.unresolvedBytes == 8192)
            #expect(estimate.privateBytes == 0 && estimate.reclaimableSharedBytes == 0)
            #expect(!estimate.reasons.isEmpty)
        }
        var changed = SharedSpaceIndex()
        changed.record(path: "/file", evidence: record(10, privateBytes: nil, unsupported: true))
        changed.record(path: "/file", evidence: record(10, allocated: 16384, privateBytes: nil, unsupported: true))
        #expect(changed.estimate().hasAllocationGap)
    }

    @Test func staleFileIdentityCannotSupplyAReclaimEstimate() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("a")
        let original = try #require(fileInfo(f.path("a")))
        try f.write("replacement", bytes: 65536)
        try FileManager.default.removeItem(atPath: f.path("a"))
        try FileManager.default.moveItem(atPath: f.path("replacement"), toPath: f.path("a"))
        var index = SharedSpaceIndex()
        index.record(path: f.path("a"), info: original)
        #expect(!index.estimate().isComplete && index.estimate().privateBytes == 0)
        #expect(index.estimate().unresolvedBytes == Int64(original.st_blocks) * 512)
    }

    @Test func realHardlinksKeepTheUnselectedFileAndSymlinkTargetUntouched() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("a", bytes: 1 << 20)
        try f.link("b", to: "a", symbolic: false)
        try f.link("pointer", to: "a")
        var index = SharedSpaceIndex()
        let original = try #require(fileInfo(f.path("a")))
        index.record(path: f.path("a"), info: original)
        index.record(path: f.path("a"), info: original)
        #expect(index.estimate().retainedSharedBytes == Int64(original.st_blocks) * 512)
        #expect(index.estimate().privateBytes == 0)
        index.record(path: f.path("b"), info: try #require(fileInfo(f.path("b"))))
        #expect(index.estimate().retainedSharedBytes == 0)
        var probe = FileAllocationProbe()
        let allocation = probe.read(path: f.path("a"), info: original)
        #expect(index.estimate().privateBytes == allocation.privateBytes ?? 0)
        var symlink = SharedSpaceIndex()
        symlink.record(path: f.path("pointer"), info: try #require(fileInfo(f.path("pointer"))))
        let pointerBytes = try f.allocated("pointer")
        #expect(symlink.estimate().footprintBytes == pointerBytes)
        #expect(FileManager.default.fileExists(atPath: f.path("b")))
        #expect(try Data(contentsOf: URL(fileURLWithPath: f.path("a"))).count == 1 << 20)
    }

    #if os(macOS)
    @Test func nativeProbeMatchesAllocationAndSeparatesPartialClones() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("a", bytes: 8 << 20)
        try #require(clonefile(f.path("a"), f.path("b"), 0) == 0)
        try #require(clonefile(f.path("a"), f.path("partial"), 0) == 0)
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: f.path("partial")))
        try handle.write(contentsOf: Data(repeating: 9, count: 1 << 20))
        try handle.close()
        var probe = FileAllocationProbe()
        let a = probe.read(path: f.path("a"), info: try #require(fileInfo(f.path("a"))))
        let b = probe.read(path: f.path("b"), info: try #require(fileInfo(f.path("b"))))
        let partial = probe.read(path: f.path("partial"), info: try #require(fileInfo(f.path("partial"))))
        #expect(a.isStable && b.isStable && partial.isStable)
        let originalBytes = try f.allocated("a")
        #expect(a.allocatedBytes == originalBytes)
        #expect(a.privateBytes == 0 && b.privateBytes == 0)
        #expect(partial.privateBytes.map { $0 > 0 && $0 < partial.allocatedBytes } == true)
        var index = SharedSpaceIndex()
        index.record(path: f.path("a"), info: try #require(fileInfo(f.path("a"))))
        index.record(path: f.path("b"), info: try #require(fileInfo(f.path("b"))))
        #expect(!index.estimate().isComplete)
        var modified = SharedSpaceIndex()
        modified.record(path: f.path("partial"), info: try #require(fileInfo(f.path("partial"))))
        #expect(modified.estimate().privateBytes == partial.privateBytes)
        #expect(!modified.estimate().isComplete)
        try f.link("kept", to: "a", symbolic: false)
        var mixed = SharedSpaceIndex()
        mixed.record(path: f.path("a"), info: try #require(fileInfo(f.path("a"))))
        mixed.record(path: f.path("b"), info: try #require(fileInfo(f.path("b"))))
        #expect(mixed.estimate().privateBytes == 0 && mixed.estimate().reclaimableSharedBytes == 0)
        #expect(mixed.estimate().retainedSharedBytes == a.allocatedBytes)
    }
    #endif
}
