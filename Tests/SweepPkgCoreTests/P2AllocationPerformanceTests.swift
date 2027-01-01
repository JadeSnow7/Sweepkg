import Foundation
@testable import SweepPkgCore
import Testing
#if os(Linux)
import Glibc
#else
import Darwin
#endif

@Suite(.serialized)
struct P2AllocationPerformanceTests {
    private var expandedLoad: Bool { ProcessInfo.processInfo.environment["SWEEPPKG_PERFORMANCE_TESTS"] == "1" }

    private func evidence(_ ino: UInt64, links: UInt64 = 1, name: UInt64? = nil) -> FileAllocationEvidence {
        var info = stat()
        info.st_dev = 1
        info.st_ino = ino_t(ino)
        return .init(identity: .init(info), allocatedBytes: 4096, privateBytes: 4096,
                     linkCount: links, linkID: name, cloneID: nil, cloneReferenceCount: nil,
                     mayShareBlocks: false, sharesAllBlocks: false, cloneMappingSupported: false,
                     isStable: true, reason: nil)
    }

    private func measure<T>(_ workload: String, entries: Int, _ operation: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        let value = try operation()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        var usage = rusage()
        #if os(macOS)
        let status = getrusage(RUSAGE_SELF, &usage)
        let peak = usage.ru_maxrss
        #else
        let status = getrusage(Int32(RUSAGE_SELF.rawValue), &usage)
        let peak = usage.ru_maxrss * 1024
        #endif
        #expect(status == 0)
        print("P2_PERF workload=\(workload) entries=\(entries) elapsed_ms=\(String(format: "%.3f", elapsed)) peak_rss_bytes=\(peak)")
        return value
    }

    @Test func repeatedHardlinkSelectionsKeepOneFootprintAndPreserveValueSemantics() {
        for count in expandedLoad ? [1024, 4096, 8192] : [256] {
            let index = measure("hardlink-index", entries: count) {
                var index = SharedSpaceIndex()
                for name in 0..<count {
                    let allocation = evidence(1, links: UInt64(count), name: UInt64(name))
                    index.record(path: "/selected/\(name)", evidence: allocation)
                    index.record(path: "/selected/\(name)", evidence: allocation)
                }
                return index
            }
            let complete = index.estimate()
            #expect(complete.footprintBytes == 4096 && complete.privateBytes == 4096 && complete.isComplete)
            var changed = index
            changed.record(path: "/selected/0", evidence: evidence(1, links: UInt64(count + 1), name: 0))
            #expect(!changed.estimate().isComplete && changed.estimate().privateBytes == 0)
            #expect(index.estimate().isComplete && index.estimate().privateBytes == 4096)
        }
    }

    @Test func manyIndependentFilesRetainConflictAndUnknownAllocationEvidence() {
        for count in expandedLoad ? [16384, 65536] : [512] {
            let index = measure("independent-index", entries: count) {
                var index = SharedSpaceIndex()
                for number in 1...count {
                    index.record(path: "/selected/\(number)", evidence: evidence(UInt64(number)))
                }
                return index
            }
            let complete = index.estimate()
            #expect(complete.footprintBytes == Int64(count) * 4096 && complete.privateBytes == complete.footprintBytes)
            #expect(complete.isComplete && complete.reasons.isEmpty)
            var changed = index
            var unknown = evidence(1)
            unknown = .init(identity: unknown.identity, allocatedBytes: 4096, privateBytes: nil,
                            linkCount: 1, linkID: nil, cloneID: nil, cloneReferenceCount: nil,
                            mayShareBlocks: nil, sharesAllBlocks: nil, cloneMappingSupported: false,
                            isStable: false, reason: "Allocation became unavailable")
            changed.record(path: "/selected/1", evidence: unknown)
            #expect(!changed.estimate().isComplete && changed.estimate().unresolvedBytes == 4096)
            #expect(changed.estimate().privateBytes == Int64(count - 1) * 4096)
            #expect(index.estimate().isComplete)
        }
    }

    @Test func compactSingleLinkRecordsPreserveEveryOptionalAttributeAndPromotionConflict() {
        let initial = evidence(1)
        let observations = [
            FileAllocationEvidence(identity: initial.identity, allocatedBytes: 4096, privateBytes: 4096,
                linkCount: 1, linkID: nil, cloneID: 1, cloneReferenceCount: nil, mayShareBlocks: false,
                sharesAllBlocks: false, cloneMappingSupported: false, isStable: true, reason: nil),
            FileAllocationEvidence(identity: initial.identity, allocatedBytes: 4096, privateBytes: 4096,
                linkCount: 1, linkID: nil, cloneID: nil, cloneReferenceCount: 1, mayShareBlocks: false,
                sharesAllBlocks: false, cloneMappingSupported: false, isStable: true, reason: nil),
            FileAllocationEvidence(identity: initial.identity, allocatedBytes: 4096, privateBytes: 4096,
                linkCount: 1, linkID: nil, cloneID: nil, cloneReferenceCount: nil, mayShareBlocks: nil,
                sharesAllBlocks: nil, cloneMappingSupported: true, isStable: true, reason: nil),
            FileAllocationEvidence(identity: initial.identity, allocatedBytes: 4096, privateBytes: nil,
                linkCount: 1, linkID: nil, cloneID: nil, cloneReferenceCount: nil, mayShareBlocks: nil,
                sharesAllBlocks: nil, cloneMappingSupported: false, isStable: false, reason: "Unavailable"),
        ]
        for observed in observations {
            var index = SharedSpaceIndex()
            index.record(path: "/selected", evidence: initial)
            index.record(path: "/selected", evidence: observed)
            #expect(index.estimate().privateBytes == 0 && index.estimate().unresolvedBytes == 4096)
            #expect(!index.estimate().isComplete)
        }
    }

    @Test func publicDiskAnalysisDeduplicatesLargeCrossDirectoryHardlinkGroups() throws {
        for count in expandedLoad ? [1024, 4096, 8192] : [256] {
            let f = try DiskAnalysisFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            try f.write("project/package.json")
            try f.write("project/pnpm-lock.yaml")
            try f.write("retained", bytes: 65536)
            for group in ["a", "b"] { try f.directory("project/node_modules/" + group) }
            for number in 0..<count {
                try f.link("project/node_modules/\(number.isMultiple(of: 2) ? "a" : "b")/\(number)",
                           to: "retained", symbolic: false)
            }
            let report = try measure("disk-hardlinks", entries: count) {
                try analyzer(f).analyze(targetPath: f.path("project/node_modules"), maxDepth: 0,
                                       staleDaysThreshold: 0)
            }
            let file = try f.allocated("retained")
            #expect(report.summary.totalPhysicalBytes == DiskFootprint.bytes(at: f.path("project/node_modules")))
            #expect(report.summary.reclaimableBytes == report.summary.totalPhysicalBytes)
            #expect(report.spaceAccounting.retainedSharedBytes == file)
            #expect(report.spaceAccounting.privateBytes == 0)
            #expect(report.spaceAccounting.estimatedImmediateReclaimBytes == nil)
            #expect(FileManager.default.fileExists(atPath: f.path("retained")))
        }
    }

    @Test func publicDiskAnalysisMeasuresLargeIndependentFileSets() async throws {
        for count in expandedLoad ? [4096, 16384] : [512] {
            let f = try DiskAnalysisFixture()
            defer { try? FileManager.default.removeItem(at: f.root) }
            try f.write("project/package.json")
            try f.write("project/pnpm-lock.yaml")
            let directory = f.path("project/node_modules")
            try f.directory("project/node_modules")
            for number in 0..<count {
                try Data(repeating: UInt8(number % 251), count: 4096)
                    .write(to: URL(fileURLWithPath: directory + "/\(number)"))
            }
            let report = try measure("disk-independent", entries: count) {
                try analyzer(f).analyze(targetPath: directory, maxDepth: 0, staleDaysThreshold: 0)
            }
            #expect(report.summary.fileCount == count)
            #expect(report.summary.totalPhysicalBytes == DiskFootprint.bytes(at: directory))
            #expect(report.summary.reclaimableBytes == report.summary.totalPhysicalBytes)
            #expect(report.spaceAccounting.privateBytes.map { $0 >= 0 && $0 <= report.summary.totalPhysicalBytes } == true)
            #expect(report.spaceAccounting.reclaimableSharedBytes == 0)
            let reclaim = ReclaimAnalyzer(
                worktreeAnalyzer: .init(gitPath: nil, homeDirectory: f.path("home"), processChecker: .init { _ in [:] }),
                cachesAnalyzer: .init(homeDirectory: f.path("home"), platform: .linux, processChecker: .init { _ in [:] }),
                volumeCollector: .init { _ in [:] },
                packageScan: { Issue.record("Unexpected package scan"); return ([], .init(byInstanceId: [:])) })
            let start = DispatchTime.now().uptimeNanoseconds
            let candidates = await reclaim.analyze(roots: [f.path("project")], includeAIRoots: false,
                                                    staleDaysThreshold: 0, top: 0, includePackages: false)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            print("P2_PERF workload=reclaim-independent entries=\(count) elapsed_ms=\(String(format: "%.3f", elapsed))")
            #expect(candidates.summary.itemCount == 1 && candidates.summary.totalBytes == report.summary.totalPhysicalBytes)
            #expect(candidates.summary.safeBytes == candidates.summary.totalBytes)
            #expect(candidates.spaceAccounting.privateBytes.map { $0 >= 0 && $0 <= candidates.summary.totalBytes } == true)
        }
    }

    @Test func absentLinkIDsStillDeduplicateParentDirectoryAliases() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("real/file")
        try f.link("retained", to: "real/file", symbolic: false)
        try f.link("alias", to: "real")
        let info = try #require(fileInfo(f.path("real/file")))
        let observed = FileAllocationEvidence(identity: .init(info), allocatedBytes: Int64(info.st_blocks) * 512,
            privateBytes: nil, linkCount: UInt64(info.st_nlink), linkID: nil, cloneID: nil,
            cloneReferenceCount: nil, mayShareBlocks: nil, sharesAllBlocks: nil,
            cloneMappingSupported: false, isStable: true, reason: nil)
        var index = SharedSpaceIndex()
        index.record(path: f.path("real/file"), evidence: observed)
        index.record(path: f.path("alias/file"), evidence: observed)
        #expect(index.estimate().retainedSharedBytes == observed.allocatedBytes)
        #expect(index.estimate().privateBytes == 0 && index.estimate().isComplete)
    }

    private func analyzer(_ fixture: DiskAnalysisFixture) -> DiskTreeAnalyzer {
        .init(homeDirectory: fixture.path("home"), platform: .linux, processChecker: .init { _ in [:] },
              volumeCollector: .init { _ in [:] })
    }
}
