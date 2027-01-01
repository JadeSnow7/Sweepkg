import Foundation
import XCTest
@testable import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ReclaimPlanningTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return URL(fileURLWithPath: canonicalPath(root.path)!)
    }
    private func write(_ name: String, root: URL, text: String = "payload") throws {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    private func planner(active: ReclaimPlanActivity = .init(paths: [], gaps: []), other: String? = nil, mountPoint: String = "/data",
                         allocation: @escaping @Sendable (String, FileAllocationEvidence) -> FileAllocationEvidence = { _, input in
        .init(identity: input.identity, allocatedBytes: input.isRegular ? 6_000_000_000 : 0,
              privateBytes: input.isRegular ? 6_000_000_000 : 0, linkCount: input.linkCount, linkID: input.linkID,
              cloneID: nil, cloneReferenceCount: nil, mayShareBlocks: false, sharesAllBlocks: false,
              cloneMappingSupported: true, isStable: true, reason: nil, isRegular: input.isRegular)
    }) -> ReclaimPlanner {
        .init(volumeCollector: .init { paths in
            Dictionary(uniqueKeysWithValues: paths.map { path in
                let mount = other.map { containsPath($0, path) } == true ? "/other" : mountPoint
                return (path, VolumeDiagnostic(mountPoint: mount, fileSystemType: "apfs", localSnapshotStatus: .supported, snapshots: [], deletedOpenFileCount: 0))
            })
        }, activity: { _ in active }, allocation: { path, evidence in
            var result = allocation(path, evidence)
            if let other, containsPath(other, path), result.isRegular {
                result = .init(identity: result.identity, allocatedBytes: 10_000_000_000, privateBytes: 10_000_000_000, linkCount: result.linkCount, linkID: result.linkID, cloneID: nil, cloneReferenceCount: nil, mayShareBlocks: false, sharesAllBlocks: false, cloneMappingSupported: true, isStable: true, reason: nil)
            }
            return result
        })
    }

    func testTargetVolumeShortfallAndStableInputOrder() throws {
        let root = try fixture()
        try write("one/.pytest_cache/data", root: root)
        try write("two/.pytest_cache/data", root: root)
        let one = root.appendingPathComponent("one").path, two = root.appendingPathComponent("two").path
        let engine = planner(other: two)
        let first = try engine.plan(roots: [one, two, one], volume: one, goalBytes: 8_000_000_000)
        let plan = try XCTUnwrap(first.plans.first)
        XCTAssertEqual(plan.goalStatus, "shortfall")
        XCTAssertEqual(plan.shortfallBytes, 2_000_000_000)
        XCTAssertEqual(plan.spaceAccounting.estimatedImmediateReclaimBytes, 6_000_000_000)
        XCTAssertEqual(plan.spaceAccounting.footprintBytes, 6_000_000_000)
        XCTAssertEqual(plan.excluded?.first { $0.reasonCodes.contains("other_volume") }?.spaceAccounting?.estimatedImmediateReclaimBytes, 10_000_000_000)
        XCTAssertEqual(plan.excluded?.first { $0.reasonCodes.contains("other_volume") }?.spaceAccounting?.footprintBytes, 10_000_000_000)
        XCTAssertEqual(plan.selected?.map(\.path), [one + "/.pytest_cache"])
        XCTAssertTrue(plan.excluded?.contains { $0.path == two + "/.pytest_cache" && $0.reasonCodes.contains("other_volume") } == true)
        let second = try engine.plan(roots: [two, one], volume: one, goalBytes: 8_000_000_000)
        XCTAssertEqual(second.plans.first?.selected?.map(\.id), plan.selected?.map(\.id))
        XCTAssertNotNil(first.observationID)
        XCTAssertEqual(second.observationID, first.observationID)
    }

    func testReassessmentDistinguishesLocationIdentityFromNewEvidence() throws {
        let root = try fixture()
        let engine = planner()
        try write("pyproject.toml", root: root, text: "[project]\nname='example'")
        try write(".pytest_cache/entry", root: root, text: "one")
        let file = root.appendingPathComponent(".pytest_cache/entry")
        func read(_ protect: [String] = [], goal: Int64 = 1) throws -> ResourceReport<ReclaimPlanDocument> {
            try engine.preview(roots: [root.path], volume: root.path, goalBytes: goal, protect: protect)
        }
        let initial = try read()
        let item = try XCTUnwrap(initial.document.plans.first?.selected?.first)
        XCTAssertEqual(initial.coverage, .complete)
        XCTAssertNotNil(initial.document.observationID)
        XCTAssertEqual(try read().change(since: initial), .unchanged)
        XCTAssertEqual(try read(goal: 2).change(since: initial), .changed)
        XCTAssertEqual(try read([file.path]).change(since: initial), .changed)
        let unresolved = try read([root.appendingPathComponent("missing").path])
        XCTAssertNil(unresolved.document.observationID)
        XCTAssertEqual(unresolved.change(since: initial), .incomplete)
        XCTAssertEqual(initial.change(since: unresolved), .incomplete)

        // An equal-length replacement keeps the location key and the apparent total.
        try Data("two".utf8).write(to: file, options: .atomic)
        let replaced = try read()
        let candidate = try XCTUnwrap(replaced.document.plans.first?.selected?.first)
        XCTAssertEqual(candidate.resourceID, item.resourceID)
        XCTAssertEqual(candidate.spaceAccounting?.footprintBytes, item.spaceAccounting?.footprintBytes)
        XCTAssertEqual(replaced.change(since: initial), .changed)
        let alias = root.appendingPathComponent("retained")
        try FileManager.default.linkItem(at: file, to: alias)
        let linked = try read()
        XCTAssertEqual(linked.change(since: replaced), .changed)
        XCTAssertEqual(try read([alias.path]).change(since: linked), .changed)
        XCTAssertFalse(linked.executionAllowed || linked.document.executionAllowed)
    }

    func testReviewDetectsLateChangesAcrossMetadataChunksWithoutReadingContents() throws {
        let root = try fixture()
        let engine = planner()
        // Byte counts stay fixed. The last record falls beyond the first chunk.
        let prefix = String(repeating: "x", count: 120)
        for index in 0..<320 {
            try write(".pytest_cache/\(prefix)-\(1000 + index)", root: root, text: "one")
        }
        let file = root.appendingPathComponent(".pytest_cache/\(prefix)-1319")
        let first = try engine.preview(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(first.coverage, .complete)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 120)], ofItemAtPath: file.path)
        let second = try engine.preview(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(second.change(since: first), .changed)
        XCTAssertEqual(try engine.preview(roots: [root.path], volume: root.path, goalBytes: 1).change(since: second), .unchanged)
    }

    func testHardlinkGroupJointSelectionAndRetainedThirdName() throws {
        let root = try fixture()
        try write("a/.pytest_cache/data", root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("b/.pytest_cache"), withIntermediateDirectories: true)
        let a = root.appendingPathComponent("a/.pytest_cache/data"), b = root.appendingPathComponent("b/.pytest_cache/data")
        try FileManager.default.linkItem(at: a, to: b)
        let engine = planner()
        let both = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(both.plans.first?.selected?.count, 2)
        XCTAssertEqual(both.plans.first?.spaceAccounting.estimatedImmediateReclaimBytes, 6_000_000_000)
        let single = try engine.plan(roots: [root.appendingPathComponent("a").path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(single.plans.first?.spaceAccounting.estimatedImmediateReclaimBytes, 0)
        let third = root.appendingPathComponent("retained")
        try FileManager.default.linkItem(at: a, to: third)
        let retained = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(retained.plans.first?.spaceAccounting.estimatedImmediateReclaimBytes, 0)
        let protected = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1, protect: [third.path])
        XCTAssertTrue(protected.plans.allSatisfy { $0.selected?.isEmpty == true })
        XCTAssertEqual(protected.plans.first?.excluded?.filter { $0.reasonCodes.contains("user_protected") }.count, 2)
    }

    func testProtectionAliasesAncestorsAndIndependentSafeWorktreeChild() throws {
        let root = try fixture()
        try write("project/package.json", root: root, text: "{}")
        try write("project/.git/HEAD", root: root, text: "ref: refs/heads/main")
        try write("project/.pytest_cache/data", root: root)
        try write("project/.ruff_cache/data", root: root)
        let alias = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("project/.pytest_cache"))
        let report = try planner().plan(roots: [root.appendingPathComponent("project").path], volume: root.path, goalBytes: 1, protect: [alias.appendingPathComponent("data").path])
        let selected = try XCTUnwrap(report.plans.first?.selected)
        XCTAssertEqual(selected.map(\.path), [root.appendingPathComponent("project/.ruff_cache").path])
        XCTAssertTrue(report.plans.first?.excluded?.contains { $0.reasonCodes.contains("source_or_worktree_unverified") } == true)
    }

    func testRecentDeeperFilesUnknownActivityAndMixedContentAreRetained() throws {
        let root = try fixture()
        try write("project/pyproject.toml", root: root, text: "[project]\nname='fixture'")
        try write("project/.pytest_cache/nested/data", root: root)
        try write("project/src/change.py", root: root)
        let old = Date(timeIntervalSinceNow: -60 * 86400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: root.appendingPathComponent("project/.pytest_cache").path)
        let recent = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1, preserveRecentDays: 30)
        XCTAssertTrue(recent.plans.first?.selected?.isEmpty == true)
        XCTAssertTrue(recent.plans.first?.excluded?.contains { $0.reasonCodes.contains("recent_activity") } == true)
        let unavailable = try planner(active: .init(paths: [], gaps: [.init(code: "open_files_unavailable", subject: "fixture", reason: "Denied")])).plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertTrue(unavailable.plans.first?.selected?.isEmpty == true)
        XCTAssertTrue(unavailable.plans.first?.excluded?.contains { $0.reasonCodes.contains("activity_unknown") } == true)
        try write("project/.pytest_cache/acceptance-report.json", root: root)
        let mixed = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertTrue(mixed.plans.first?.selected?.isEmpty == true)
        XCTAssertTrue(mixed.plans.first?.excluded?.contains { $0.reasonCodes.contains("protected_content") } == true)
    }

    func testSourceAndPersistentAncestorsAndBrokenManifestsNeverBecomeSafe() throws {
        let root = try fixture()
        for parent in [".codex/sessions", "models", "volumes", ".git", "doc/acceptance"] { try write(parent + "/.pytest_cache/data", root: root) }
        try write("bad/package.json", root: root, text: "{invalid")
        try write("bad/.ruff_cache/data", root: root)
        try write("mixed/.pytest_cache/app.swift", root: root)
        try write("artifact/Package.swift", root: root, text: "// swift-tools-version: 6.0")
        try write("artifact/.build/doc/acceptance/result.md", root: root)
        try write("weights/Package.swift", root: root, text: "// swift-tools-version: 6.0")
        try write("weights/.build/weights/model.safetensors", root: root)
        let report = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertTrue(report.plans.allSatisfy { $0.selected?.isEmpty == true })
    }

    func testPartialAllocationRemainsUnknownAndMissingComponentCannotRedirectScan() throws {
        let root = try fixture()
        try write(".pytest_cache/data", root: root)
        let engine = planner(allocation: { _, input in
            .init(identity: input.identity, allocatedBytes: input.isRegular ? 100 : 0,
                  privateBytes: input.isRegular ? 20 : 0, linkCount: input.linkCount, linkID: input.linkID,
                  cloneID: nil, cloneReferenceCount: nil, mayShareBlocks: true, sharesAllBlocks: false,
                  cloneMappingSupported: false, isStable: true, reason: nil, isRegular: input.isRegular)
        })
        let report = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(report.plans.first?.goalStatus, "unknown")
        XCTAssertNil(report.plans.first?.shortfallBytes)
        XCTAssertEqual(report.plans.first?.spaceAccounting.unresolvedBytes, 80)
        let bad = try engine.plan(roots: [root.path + "/absent/.."], volume: root.path, goalBytes: 1)
        XCTAssertEqual(bad.coverage, "unavailable")
        XCTAssertTrue(bad.plans.isEmpty)
        XCTAssertTrue(bad.plans.allSatisfy { $0.selected?.isEmpty == true })
        let missingVolume = try engine.plan(roots: [root.path], volume: root.path + "/absent/..", goalBytes: 1)
        XCTAssertEqual(missingVolume.coverage, "unavailable")
        XCTAssertTrue(missingVolume.plans.isEmpty)
    }

    func testDownloadAndCompileOnlyEnterRecommendedAndUnknownProtectionBlocks() throws {
        let root = try fixture()
        try write("project/Package.swift", root: root, text: "// swift-tools-version: 6.0")
        try write("project/.build/data", root: root)
        try write("project/.npm/_cacache/data", root: root)
        let report = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 20_000_000_000)
        XCTAssertEqual(report.plans.count, 2)
        XCTAssertTrue(report.plans.first?.selected?.isEmpty == true)
        XCTAssertEqual(report.plans.last?.selected?.map(\.rebuildCost), ["download", "compile"])
        let blocked = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1, protect: [root.path + "/missing"])
        XCTAssertEqual(blocked.coverage, "partial")
        XCTAssertTrue(blocked.plans.allSatisfy { $0.selected?.isEmpty == true })
        XCTAssertTrue(blocked.gaps.contains { $0.code == "protection_unresolved" })
    }
    func testExplicitCacheRootAndIndependentSafeBuildChildRemainEligible() throws {
        let root = try fixture()
        try write(".npm/_cacache/data", root: root)
        let cache = root.appendingPathComponent(".npm/_cacache").path
        let own = try planner().plan(roots: [cache], volume: root.path, goalBytes: 1)
        XCTAssertEqual(own.plans.last?.selected?.map(\.path), [cache])
        try write("project/Package.swift", root: root, text: "// swift-tools-version: 6.0")
        try write("project/.build/src/retain.swift", root: root)
        try write("project/.build/out/Products/binary", root: root)
        let project = root.appendingPathComponent("project").path
        let result = try planner().plan(roots: [project], volume: root.path, goalBytes: 1)
        XCTAssertEqual(result.plans.last?.selected?.map(\.path), [project + "/.build/out"])
        XCTAssertTrue(result.plans.last?.excluded?.contains { $0.path == project + "/.build" && $0.reasonCodes.contains("protected_content") } == true)
    }

    func testDirectoryNamesDoNotProveProjectsAndNestedSourceIsProtected() throws {
        let root = try fixture()
        try write("only-name/.build/out/Products/data", root: root)
        try write("arbitrary/_npx/stuff/data", root: root)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bad-marker/Package.swift"), withIntermediateDirectories: true)
        try write("bad-marker/.build/data", root: root)
        try write("bad-lock/package.json", root: root, text: "{}")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("bad-lock/package-lock.json"), withIntermediateDirectories: false)
        try write("bad-lock/node_modules/pkg/index.js", root: root)
        try write("typescript/Package.swift", root: root, text: "// swift-tools-version: 6.0")
        try write("typescript/.build/src/mine.ts", root: root)
        try write("nested/.pytest_cache/package.json", root: root, text: "{}")
        try write("nested/.pytest_cache/src/code.js", root: root)
        let result = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertTrue(result.plans.allSatisfy { $0.selected?.isEmpty == true })
        for plan in result.plans {
            let ids = (plan.selected ?? []).map(\.id) + (plan.excluded ?? []).map(\.id)
            XCTAssertEqual(ids.count, Set(ids).count)
        }
        let refs = Set((result.evidence ?? []).map(\.id))
        XCTAssertTrue((result.findings ?? []).allSatisfy { !$0.evidenceRefs.isEmpty && Set($0.evidenceRefs).isSubset(of: refs) })
        XCTAssertEqual(result.summary.blockerCount, result.findings?.filter { $0.severity == "blocker" }.count)
    }

    func testFullClonesRetainThirdReferenceAndNeverPromiseConditionalGain() throws {
        let root = try fixture()
        try write("a/.pytest_cache/data", root: root)
        try write("b/.pytest_cache/data", root: root)
        let engine = planner(allocation: { _, input in
            .init(identity: input.identity, allocatedBytes: input.isRegular ? 100 : 0, privateBytes: 0,
                linkCount: input.linkCount, linkID: input.linkID, cloneID: input.isRegular ? 42 : nil,
                cloneReferenceCount: input.isRegular ? 3 : nil, mayShareBlocks: true, sharesAllBlocks: input.isRegular,
                cloneMappingSupported: true, isStable: true, reason: nil, isRegular: input.isRegular)
        })
        let partial = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(partial.plans.first?.spaceAccounting.estimatedImmediateReclaimBytes, 0)
        XCTAssertEqual(partial.plans.first?.spaceAccounting.retainedSharedBytes, 100)
        try write("c/.pytest_cache/data", root: root)
        let complete = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertEqual(complete.plans.first?.selected?.count, 3)
        XCTAssertEqual(complete.plans.first?.goalStatus, "unknown")
        XCTAssertEqual(complete.plans.first?.spaceAccounting.reclaimableSharedBytes, 100)
        XCTAssertNil(complete.plans.first?.shortfallBytes)
    }

    func testNarrowRootsRetainProtectedPathComponentsButMountNamesAreNotContent() throws {
        let root = try fixture()
        let protected = [".codex/sessions/key", ".ollama/MODELS/m", "doc/acceptance/measurements", "project/.git/objects", "EviDeNcE"]
        for parent in protected { try write(parent + "/.pytest_cache/data", root: root) }
        let broad = try planner().plan(roots: [root.path], volume: root.path, goalBytes: 1)
        XCTAssertTrue(broad.plans.allSatisfy { $0.selected?.isEmpty == true })
        for parent in protected {
            let path = root.appendingPathComponent(parent + "/.pytest_cache").path
            let narrow = try planner().plan(roots: [path], volume: root.path, goalBytes: 1)
            XCTAssertTrue(narrow.plans.allSatisfy { $0.selected?.isEmpty == true }, parent)
            XCTAssertTrue(narrow.plans.first?.excluded?.contains { $0.reasonCodes.contains("protected_content") } == true, parent)
        }
        try write("mounts/models/.pytest_cache/data", root: root)
        let mount = root.appendingPathComponent("mounts/models").path
        let external = try planner(mountPoint: mount).plan(roots: [mount], volume: mount, goalBytes: 1)
        XCTAssertEqual(external.plans.first?.selected?.map(\.path), [mount + "/.pytest_cache"])
    }

    func testJointMarginalBenefitOutranksSingleItemsAndTiesUseStablePath() throws {
        let root = try fixture()
        for name in ["a", "b", "c", "d"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(name + "/.pytest_cache"), withIntermediateDirectories: true) }
        try write("a/.pytest_cache/data", root: root)
        try FileManager.default.linkItem(at: root.appendingPathComponent("a/.pytest_cache/data"), to: root.appendingPathComponent("b/.pytest_cache/data"))
        try write("c/.pytest_cache/data", root: root)
        try write("d/.pytest_cache/data", root: root)
        let engine = planner(allocation: { path, input in
            let bytes: Int64 = !input.isRegular ? 0 : path.contains("/c/") || path.contains("/d/") ? 80 : 100
            return .init(identity: input.identity, allocatedBytes: bytes, privateBytes: bytes,
                linkCount: input.linkCount, linkID: input.linkID, cloneID: nil, cloneReferenceCount: nil,
                mayShareBlocks: false, sharesAllBlocks: false, cloneMappingSupported: true, isStable: true, reason: nil, isRegular: input.isRegular)
        })
        let report = try engine.plan(roots: [root.path], volume: root.path, goalBytes: 100)
        XCTAssertEqual(report.plans.first?.selected?.map(\.path), [root.path + "/a/.pytest_cache", root.path + "/b/.pytest_cache"])
        let ties = try engine.plan(roots: [root.path + "/d", root.path + "/c"], volume: root.path, goalBytes: 80)
        XCTAssertEqual(ties.plans.first?.selected?.map(\.path), [root.path + "/c/.pytest_cache"])
    }

}
