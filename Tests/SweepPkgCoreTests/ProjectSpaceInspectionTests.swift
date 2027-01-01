import Foundation
import XCTest
@testable import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectSpaceInspectionTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func write(_ text: String, _ path: String, root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func allocated(_ url: URL) throws -> Int64 {
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        return Int64(info.st_blocks) * 512
    }

    func testStableOccupancyKeepsRetainedReferencesAndKnownZero() throws {
        let root = try fixture()
        try write(String(repeating: "x", count: 65536), "workspace/dist/a", root: root)
        try FileManager.default.linkItem(at: root.appendingPathComponent("workspace/dist/a"), to: root.appendingPathComponent("retained"))
        let report = try ProjectSpaceInspector().inspect(path: root.appendingPathComponent("workspace").path)
        let bytes = try allocated(root.appendingPathComponent("workspace/dist/a"))
        let expected = try allocated(root.appendingPathComponent("workspace")) + allocated(root.appendingPathComponent("workspace/dist")) + bytes
        XCTAssertTrue(report.spaceAccounting.measurementComplete)
        XCTAssertEqual(report.spaceAccounting.stableFootprintBytes, expected)
        XCTAssertEqual(report.spaceAccounting.pathBytes, expected)
        XCTAssertEqual(report.summary.fileCount, 1)
        XCTAssertEqual(report.spaceAccounting.retainedSharedBytes, bytes, String(describing: report.spaceAccounting))
        XCTAssertNil(report.spaceAccounting.estimatedImmediateReclaimBytes)
        XCTAssertEqual(report.sharedFiles?.first?.linkCount, 2)
        XCTAssertEqual(report.sharedFiles?.first?.sources.count, 1)
        try write("", "zero", root: root)
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let zero = try ProjectSpaceInspector().inspect(path: empty.path)
        let directoryBytes = try allocated(empty)
        XCTAssertEqual(zero.spaceAccounting.stableFootprintBytes, directoryBytes)
        XCTAssertTrue(zero.spaceAccounting.measurementComplete)
        XCTAssertEqual(zero.spaceAccounting.privateBytes, 0)
        XCTAssertEqual(zero.spaceAccounting.unresolvedBytes, directoryBytes)
        XCTAssertEqual(zero.coverage, "complete")
        XCTAssertTrue(zero.gaps.isEmpty)
        if directoryBytes > 0 { XCTAssertFalse(zero.spaceAccounting.confidenceReasons.isEmpty) }
        let zeroFile = root.appendingPathComponent("only-zero")
        try FileManager.default.createDirectory(at: zeroFile, withIntermediateDirectories: false)
        try write("", "only-zero/empty", root: root)
        let zeroScan = try ProjectSpaceInspector().inspect(path: zeroFile.path)
        XCTAssertTrue(zeroScan.spaceAccounting.measurementComplete)
        XCTAssertEqual(zeroScan.coverage, "complete")
        XCTAssertTrue(zeroScan.gaps.isEmpty)
        XCTAssertEqual(zeroScan.summary.fileCount, 1)
        XCTAssertEqual(try allocated(zeroFile.appendingPathComponent("empty")), 0)
        XCTAssertEqual(zeroScan.spaceAccounting.privateBytes, 0)
        XCTAssertEqual(zeroScan.spaceAccounting.unresolvedBytes, try allocated(zeroFile))
    }

    private func allocationEntry(_ ino: UInt64, kind: mode_t, bytes: Int64 = 4096,
                                 privateBytes: Int64? = nil, clone: UInt64? = nil,
                                 references: UInt32? = nil, full: Bool = false) -> ProjectSpaceEntry {
        var info = stat()
        info.st_dev = 1
        info.st_ino = ino_t(truncatingIfNeeded: ino)
        info.st_mode = kind | 0o755
        info.st_nlink = 1
        info.st_blocks = blkcnt_t(bytes / 512)
        let path = "/scope/\(ino)"
        var probe = FileAllocationProbe()
        let allocation = kind == S_IFREG ? FileAllocationEvidence(
            identity: FileIdentity(info), allocatedBytes: bytes, privateBytes: privateBytes,
            linkCount: 1, linkID: nil, cloneID: clone, cloneReferenceCount: references,
            mayShareBlocks: full, sharesAllBlocks: full, cloneMappingSupported: false,
            isStable: true, reason: nil) : probe.read(path: path, info: info)
        return .init(path: path, info: info, allocation: allocation,
                     source: .init(path: path, projectRoot: nil, worktreeRoot: nil,
                                   category: "unknown", source: "/scope"))
    }

    private func allocationDocument(_ entries: [ProjectSpaceEntry]) -> ProjectSpaceDocument {
        ProjectSpaceInspector.document(scope: .init(root: "/scope", path: "/scope", inputPath: "/scope"),
            scanRoot: "/scope", scan: .init(entries: entries, projects: [], gaps: [], measurementComplete: true),
            unavailable: false)
    }

    func testDirectoryMetadataRemainsUnresolvedWithoutAScanGap() {
        let directory = allocationEntry(1, kind: mode_t(S_IFDIR))
        for entries in [[directory], [directory, allocationEntry(2, kind: mode_t(S_IFREG), privateBytes: 4096)]] {
            let report = allocationDocument(entries)
            XCTAssertEqual(report.coverage, "complete")
            XCTAssertTrue(report.gaps.isEmpty)
            XCTAssertEqual(report.spaceAccounting.footprintBytes, Int64(entries.count) * 4096)
            XCTAssertEqual(report.spaceAccounting.unresolvedBytes, 4096)
            XCTAssertFalse(report.spaceAccounting.confidenceReasons.isEmpty)
            XCTAssertEqual(report.spaceAccounting.privateBytes, Int64(entries.count - 1) * 4096)
            XCTAssertNil(report.spaceAccounting.estimatedImmediateReclaimBytes)
        }
    }

    func testSpecialFilesUnknownPrivateBytesAndCloneMappingStillHaveAllocationGaps() {
        let directory = allocationEntry(1, kind: mode_t(S_IFDIR))
        let cases = [
            [allocationEntry(2, kind: mode_t(S_IFIFO))],
            [allocationEntry(2, kind: mode_t(S_IFREG))],
            [allocationEntry(2, kind: mode_t(S_IFREG), privateBytes: 0, clone: 42, references: 2, full: true),
             allocationEntry(3, kind: mode_t(S_IFREG), privateBytes: 0, clone: 42, references: 2, full: true)],
        ]
        for entries in cases {
            let report = allocationDocument([directory] + entries)
            XCTAssertEqual(report.coverage, "partial")
            XCTAssertTrue(report.gaps.contains { $0.code == "allocation_unresolved" })
            XCTAssertGreaterThan(report.spaceAccounting.unresolvedBytes ?? 0, 4096)
            XCTAssertNil(report.spaceAccounting.estimatedImmediateReclaimBytes)
        }
    }

    func testStableOrdinaryFilesHaveCompleteOccupancyCoverage() throws {
        let root = try fixture()
        try write(String(repeating: "a", count: 65536), "source.swift", root: root)
        let report = try ProjectSpaceInspector().inspect(path: root.path)
        XCTAssertEqual(report.coverage, "complete")
        XCTAssertTrue(report.gaps.isEmpty)
        XCTAssertTrue(report.spaceAccounting.measurementComplete)
        XCTAssertNil(report.spaceAccounting.estimatedImmediateReclaimBytes)
        #if os(Linux)
        XCTAssertEqual(report.spaceAccounting.unresolvedBytes, report.spaceAccounting.footprintBytes)
        XCTAssertEqual(report.spaceAccounting.privateBytes, 0)
        XCTAssertFalse(report.spaceAccounting.confidenceReasons.isEmpty)
        #endif
    }

    func testDeepDependenciesDoNotBecomeProjectsAndInspectStaysLightweight() throws {
        let root = try fixture()
        try write("{}", "workspace/package.json", root: root)
        var dependency = "workspace/node_modules/pkg"
        for _ in 0..<50 {
            try write("{}", dependency + "/package.json", root: root)
            dependency += "/node_modules/pkg"
        }
        try write("payload", dependency + "/data", root: root)
        let denied = root.appendingPathComponent("workspace/denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: false)
        XCTAssertEqual(chmod(denied.path, 0), 0)
        defer { _ = chmod(denied.path, 0o700) }
        let ordinary = try ProjectInspector().inspect(path: root.appendingPathComponent("workspace").path)
        XCTAssertEqual(ordinary.coverage, "complete")
        XCTAssertFalse(ordinary.gaps.contains { $0.subject.contains("denied") })
        let report = try ProjectSpaceInspector().inspect(path: root.appendingPathComponent("workspace").path)
        XCTAssertEqual(report.projects?.count, 1)
        XCTAssertEqual(report.summary.fileCount, 52)
        XCTAssertTrue(report.resources?.contains { $0.category == "dependency" && $0.footprintBytes > 0 } == true)
        XCTAssertTrue(report.gaps.contains { $0.code == "directory_access_denied" })
    }

    private func writer(_ mode: String, root: URL) throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-c", """
        import os, sys, select, time
        root, mode = sys.argv[1:]
        path = os.path.join(root, '000-changing')
        print('ready', flush=True)
        while not select.select([sys.stdin], [], [], 0)[0]:
            if mode == 'grow':
                with open(path, 'ab') as f: f.write(b'x' * 1024)
            elif mode == 'replace':
                temporary = os.path.join(root, 'replacement')
                with open(temporary, 'wb') as f: f.write(b'b' * 4096)
                os.replace(temporary, path)
            elif mode == 'rewrite':
                with open(path, 'r+b') as f: f.write(b'b' * 4096)
            else:
                link = os.path.join(root, 'reference')
                os.link(path, link)
                time.sleep(.0005)
                os.unlink(link)
            time.sleep(.0005)
        """, root.path, mode]
        let home = root.appendingPathComponent("isolated-home")
        let temporary = root.appendingPathComponent("isolated-tmp")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        process.environment = ["PATH": root.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": home.path,
            "CFFIXED_USER_HOME": home.path, "TMPDIR": temporary.path + "/", "PYTHONDONTWRITEBYTECODE": "1",
            "SWEEP_PKG_REGISTRY_PATH": root.appendingPathComponent("registry.json").path,
            "SWEEP_PKG_STATE_DIR": root.appendingPathComponent("state").path]
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let ready = output.fileHandleForReading.readData(ofLength: 6)
        XCTAssertEqual(String(decoding: ready, as: UTF8.self), "ready\n")
        return (process, input)
    }

    func testContinuousGrowthSameSizeReplacementRewriteAndLinkChangesInvalidateMeasurement() throws {
        for mode in ["grow", "replace", "rewrite", "links"] {
            let root = try fixture()
            try write(String(repeating: "a", count: 4096), "000-changing", root: root)
            for index in 0..<1500 { try write("fixture", "zz-fill/\(index)", root: root) }
            let (process, input) = try writer(mode, root: root)
            defer {
                input.fileHandleForWriting.closeFile()
                if process.isRunning { process.waitUntilExit() }
            }
            let report = try ProjectSpaceInspector().inspect(path: root.path)
            XCTAssertFalse(report.spaceAccounting.measurementComplete, mode)
            XCTAssertNil(report.spaceAccounting.stableFootprintBytes, mode)
            XCTAssertNil(report.spaceAccounting.privateBytes, mode)
            XCTAssertNil(report.spaceAccounting.estimatedImmediateReclaimBytes, mode)
            XCTAssertTrue(report.gaps.contains { $0.code == "scan_changed" && $0.subject.hasSuffix("000-changing") }, mode)
            XCTAssertEqual(report.coverage, "partial", mode)
        }
    }
    func testExactKnownCachePathsDoNotClaimTheirParentOrUserData() throws {
        let root = try fixture()
        try write("{}", "package.json", root: root)
        for path in [".npm/_cacache/content", ".gradle/caches/item", ".cache/uv/item", ".cargo/registry/cache/item"] {
            try write("cache", path, root: root)
        }
        for path in [".npm/credentials", ".gradle/user-data", ".cache/custom/item", ".cache/huggingface/model"] {
            try write("data", path, root: root)
        }
        let report = try ProjectSpaceInspector().inspect(path: root.path)
        let resources = try XCTUnwrap(report.resources)
        let caches = resources.filter { $0.category == "cache" }.map(\.source)
        XCTAssertEqual(Set(caches), Set([".npm/_cacache", ".gradle/caches", ".cache/uv", ".cargo/registry/cache"].map { URL(fileURLWithPath: canonicalPath(root.path)!).appendingPathComponent($0).path }))
        XCTAssertTrue(resources.contains { $0.category == "unknown" && $0.footprintBytes > 0 })
    }

}
