import Foundation
@testable import SweepPkgCore
import Testing

struct P2ReclaimIntegrationTests {
    private let idle = ProcessActivityChecker { _ in [:] }

    private func volumes() -> VolumeDiagnosticsCollector {
        .init { paths in
            let volume = VolumeDiagnostic(mountPoint: "/", fileSystemType: "ext4", localSnapshotStatus: .unsupported,
                                          deletedOpenFileCount: 0)
            return Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) })
        }
    }

    private func analyzer(_ f: DiskAnalysisFixture) -> ReclaimAnalyzer {
        .init(worktreeAnalyzer: .init(gitPath: nil, homeDirectory: f.path("home"), processChecker: idle),
              cachesAnalyzer: .init(homeDirectory: f.path("home"), platform: .linux, processChecker: idle, pnpmVersion: { 11 }),
              volumeCollector: volumes(),
              packageScan: { Issue.record("Unexpected package scan"); return ([], .init(byInstanceId: [:])) })
    }

    @Test func reclaimPreservesCacheHardlinkDeduplicationAndCautionOwnership() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let paths = ["home/.npm/_npx/aaa", "home/.local/share/pnpm/store/v12", "home/.local/share/pnpm/store/v11"]
        for path in paths { try f.write(path + "/data") }
        try f.write(paths[0] + "/shared", bytes: 65536)
        for path in paths.dropFirst() { try f.link(path + "/shared", to: paths[0] + "/shared", symbolic: false) }
        let caches = CachesAnalyzer(homeDirectory: f.path("home"), platform: .linux, processChecker: idle,
                                    pnpmVersion: { 11 }).analyze()
        let report = await analyzer(f).analyze(roots: [f.root.path], includeAIRoots: false, top: 0, includePackages: false)
        #expect(report.items.count == 3)
        #expect(report.summary.totalBytes == caches.summary.totalBytes)
        #expect(report.summary.safeBytes == caches.summary.safeBytes)
        #expect(report.summary.cautionBytes == caches.summary.cautionBytes)
        #expect(report.bySource.reduce(0) { $0 + $1.totalBytes } == report.summary.totalBytes)
        #expect(report.byCategory.reduce(0) { $0 + $1.totalBytes } == report.summary.totalBytes)
        #expect(report.items.map(\.sizeBytes).reduce(0, +) > report.summary.totalBytes)
    }

    @Test func reclaimDeduplicatesHardlinksAcrossArtifactAndCautionCache() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("project/Package.swift")
        try f.write("project/.build/debug/tool", bytes: 65536)
        try f.directory("home/.codex/sessions")
        try f.link("home/.codex/sessions/tool", to: "project/.build/debug/tool", symbolic: false)
        let report = await analyzer(f).analyze(roots: [f.path("project")], includeAIRoots: false,
                                              staleDaysThreshold: 0, top: 0, includePackages: false)
        let artifact = try #require(report.items.first { $0.source == .artifact })
        let cache = try #require(report.items.first { $0.source == .cache })
        let shared = try f.allocated("project/.build/debug/tool")
        #expect(report.summary.totalBytes == artifact.sizeBytes + cache.sizeBytes - shared)
        #expect(report.summary.safeBytes == artifact.sizeBytes - shared)
        #expect(report.summary.cautionBytes == cache.sizeBytes)
        #expect(report.bySource.first { $0.source == .artifact }?.safeBytes == artifact.sizeBytes - shared)
        #expect(report.byCategory.first { $0.category == .aiData }?.cautionBytes == cache.sizeBytes)
    }

    @Test func diskGivesTheOnlyCautionCachePriorityOverAnEarlierSafeArtifact() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("aaa-project/package.json")
        try f.write("aaa-project/dist/output.js", bytes: 65536)
        try f.directory("home/.codex/sessions")
        try f.link("home/.codex/sessions/shared", to: "aaa-project/dist/output.js", symbolic: false)
        let reclaim = await analyzer(f).analyze(roots: [f.path("aaa-project")], includeAIRoots: false,
                                               staleDaysThreshold: 0, top: 0, includePackages: false)
        let disk = try DiskTreeAnalyzer(homeDirectory: f.path("home"), platform: .linux, processChecker: idle,
                                        volumeCollector: volumes()).analyze(targetPath: f.root.path, staleDaysThreshold: 0)
        let shared = try f.allocated("aaa-project/dist/output.js")
        #expect(reclaim.summary.cautionCount == 1 && reclaim.summary.safeCount == 1)
        #expect(disk.summary.reclaimableBytes == reclaim.summary.safeBytes)
        #expect(disk.summary.cautionBytes == reclaim.summary.cautionBytes)
        #expect(disk.byCategory.first { $0.category == .aiData }?.cautionBytes == reclaim.summary.cautionBytes)
        #expect(disk.spaceAccounting.retainedSharedBytes == shared)
        #expect(!disk.spaceAccounting.confidenceReasons.contains { $0.contains("Selected files changed") })
    }

    @Test func retainedExternalHardlinkCannotBeEstimatedAsFullyReclaimable() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("project/Package.swift")
        try f.write("project/.build/debug/tool", bytes: 65536)
        try f.link("retained", to: "project/.build/debug/tool", symbolic: false)
        let report = await analyzer(f).analyze(roots: [f.path("project")], includeAIRoots: false,
                                              staleDaysThreshold: 0, top: 0, includePackages: false)
        let artifact = try #require(report.items.first { $0.source == .artifact })
        let retainedBytes = try f.allocated("retained")
        #expect(artifact.safety == .safe)
        #expect(report.spaceAccounting.retainedSharedBytes == retainedBytes)
        #expect(report.spaceAccounting.privateBytes != nil && report.spaceAccounting.unresolvedBytes != nil)
        if let estimate = report.spaceAccounting.estimatedImmediateReclaimBytes {
            #expect(estimate <= artifact.sizeBytes - retainedBytes)
        }
        let disk = try DiskTreeAnalyzer(homeDirectory: f.path("home"), platform: .linux, processChecker: idle,
                                        volumeCollector: volumes()).analyze(targetPath: f.path("project/.build"),
                                                                           staleDaysThreshold: 0)
        if let estimate = disk.spaceAccounting.estimatedImmediateReclaimBytes {
            #expect(estimate <= disk.summary.totalPhysicalBytes - retainedBytes)
        }
        #expect(disk.spaceAccounting.retainedSharedBytes == retainedBytes)
        #expect(FileManager.default.fileExists(atPath: f.path("retained")))
    }

    @Test func twoSafeDistDirectoriesIncludeEveryHardlinkName() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        for project in ["a", "b"] {
            try f.write(project + "/package.json")
            try f.directory(project + "/dist")
        }
        try f.write("a/dist/output.js", bytes: 65536)
        try f.link("b/dist/output.js", to: "a/dist/output.js", symbolic: false)
        let bytes = try f.allocated("a/dist/output.js")
        let total = bytes + (try f.allocated("a/dist")) + (try f.allocated("b/dist"))
        let report = await analyzer(f).analyze(roots: [f.root.path], includeAIRoots: false,
                                              staleDaysThreshold: 0, top: 0, includePackages: false)
        #expect(report.items.count == 2 && report.summary.safeCount == 2)
        #expect(report.summary.totalBytes == total)
        #expect(report.spaceAccounting.retainedSharedBytes == 0)
        #expect(report.spaceAccounting.privateBytes != nil && report.spaceAccounting.unresolvedBytes != nil)
        let disk = try DiskTreeAnalyzer(homeDirectory: f.path("home"), platform: .linux, processChecker: idle,
                                        volumeCollector: volumes()).analyze(targetPath: f.root.path, staleDaysThreshold: 0)
        #expect(disk.summary.reclaimableBytes == total)
        #expect(disk.spaceAccounting.retainedSharedBytes == 0)
        #expect(!disk.spaceAccounting.confidenceReasons.contains { $0.contains("changed") })
        #if os(macOS)
        #expect(report.spaceAccounting.privateBytes == bytes)
        #expect(report.spaceAccounting.estimatedImmediateReclaimBytes == bytes)
        #expect(disk.spaceAccounting.privateBytes == bytes)
        #expect(disk.spaceAccounting.estimatedImmediateReclaimBytes == bytes)
        #endif
    }

    @Test(arguments: [".cache/node-gyp", ".npm/_cacache", ".local/share/pnpm/store/v11"])
    func directCacheRemovalAndToolCleanupHaveDistinctEstimateScopes(relative: String) async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("home/" + relative + "/data", bytes: 65536)
        let report = await analyzer(f).analyze(roots: [f.root.path], includeAIRoots: false, top: 0, includePackages: false)
        #expect(report.summary.safeCount == 1)
        #expect(!report.warnings.contains { $0.contains("deletion scope") })
        #expect(report.spaceAccounting.privateBytes != nil && report.spaceAccounting.unresolvedBytes != nil)
        let toolDecidesScope = relative != ".cache/node-gyp"
        #expect(report.spaceAccounting.confidenceReasons.contains { $0.contains("deletion scope") } == toolDecidesScope)
        if toolDecidesScope {
            #expect(report.spaceAccounting.estimatedImmediateReclaimBytes == nil)
        } else {
            #if os(macOS)
            let bytes = try f.allocated("home/" + relative + "/data")
            #expect(report.spaceAccounting.privateBytes == bytes)
            #expect(report.spaceAccounting.estimatedImmediateReclaimBytes == bytes)
            #endif
        }
    }

    @Test func orphanDependencyFilesParticipateInCrossSourceDeduplication() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("pkg/tool")
        try f.write("dependency/library", bytes: 65536)
        try f.write("project/package.json")
        try f.directory("project/dist")
        try f.link("project/dist/library", to: "dependency/library", symbolic: false)
        let orphan = Package(name: "tool", version: "1", providerID: "homebrew_formula", installPath: f.path("pkg"))
        let dependency = Package(name: "library", version: "1", providerID: "homebrew_formula", installPath: f.path("dependency"))
        let scan = PackageScanResult(providerID: "homebrew_formula", displayName: "Homebrew", status: .ok,
                                     packages: [orphan, dependency])
        let metadata = DependencyCollectionResult(byInstanceId: [
            orphan.analysisKey: .init(directDependencies: ["library"], installedOnRequest: false),
            dependency.analysisKey: .init(directDependencies: [], installedOnRequest: false)
        ])
        let analysis = ReclaimAnalyzer(worktreeAnalyzer: .init(gitPath: nil, homeDirectory: f.path("home"), processChecker: idle),
                                       cachesAnalyzer: .init(homeDirectory: f.path("home"), platform: .linux, processChecker: idle),
                                       volumeCollector: volumes(), packageScan: { ([scan], metadata) })
        let report = await analysis.analyze(roots: [f.path("project")], includeAIRoots: false,
                                            staleDaysThreshold: 0, top: 0)
        let package = try #require(report.items.first { $0.source == .packageOrphan })
        let artifact = try #require(report.items.first { $0.source == .artifact })
        let shared = try f.allocated("dependency/library")
        #expect(package.sizeBytes == DiskFootprint.bytes(at: f.path("pkg")) + DiskFootprint.bytes(at: f.path("dependency")))
        #expect(report.summary.totalBytes == package.sizeBytes + artifact.sizeBytes - shared)
        #expect(report.bySource.reduce(0) { $0 + $1.totalBytes } == report.summary.totalBytes)
        #expect(report.spaceAccounting.retainedSharedBytes == shared)
        let toolBytes = try f.allocated("pkg/tool")
        #expect(report.spaceAccounting.unresolvedBytes! >= toolBytes)
    }
}
