import Foundation
@testable import SweepPkgCore
import Testing

struct P1RecoveryTests {
    private let verifier = ReclaimVerifier(volumeCollector: .init { paths in
        let volume = VolumeDiagnostic(mountPoint: "/", fileSystemType: "test", availableBytes: 100, usedBytes: 100,
                                      vmVolumeUsedBytes: nil, localSnapshotStatus: .unsupported,
                                      snapshots: nil, deletedOpenFileCount: 0)
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, volume) })
    })

    @Test func workspaceLinksAfterRemovingRootDependencies() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.write("pnpm-lock.yaml")
        try f.write("pnpm-workspace.yaml")
        try f.write("apps/desktop/package.json")
        let package = "node_modules/.pnpm/pkg@1/lib"
        try f.write(package)
        let links = ["apps/desktop/node_modules/@scope/pkg", "apps/server/node_modules/.bin/tool"]
        for link in links {
            try f.directory((link as NSString).deletingLastPathComponent)
            try FileManager.default.createSymbolicLink(atPath: f.path(link), withDestinationPath: "../../../../" + package)
            #expect(canonicalPath(f.path(link)) == f.path(package))
        }
        try f.link("old", to: "node_modules-other/missing")
        for dir in [".git", "target", ".build", "venv", ".venv", "DerivedData",
                    "apps/server/node_modules/.pnpm", "apps/server/node_modules/intact/src"] {
            try f.directory(dir)
            try f.link(dir + "/ignore", to: package)
        }
        let before = f.root.appendingPathComponent("before.json")
        let checkpoint = await verifier.checkpoint(paths: [f.path("node_modules")])
        #expect(checkpoint.projectBaselines == nil)
        try ReclaimCheckpointStore.save(checkpoint, to: before)
        try FileManager.default.removeItem(atPath: f.path("node_modules"))
        let report = try await verifier.verify(beforeFile: before.path)
        #expect(report.isComplete && report.integrity.passed)
        #expect(report.affectedProjects?.count == 1)
        let affected = try #require(report.affectedProjects?.first)
        #expect(affected.projectPath == f.root.path && affected.isComplete)
        #expect(affected.brokenSymlinkCount == 2)
        #expect(affected.sampleBrokenLinks.map(\.linkPath) == links.map(f.path))
        #expect(affected.sampleBrokenLinks.allSatisfy { $0.targetPath == f.path(package) })
        #expect(affected.recoveryCommands == ["pnpm install"])
        #expect(report.recommendations.contains { $0.contains("affected projects") })
    }

    @Test func nestedTargetsPreferWorkspaceAndFilterUnrelatedLinks() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        for file in ["package.json", "yarn.lock", "apps/web/package.json", "apps/web/dist/output", "apps/web/build/temp"] {
            try f.write(file)
        }
        try f.link("tool", to: "apps/web/dist/output")
        try f.link("old", to: "unrelated")
        let before = f.root.appendingPathComponent("before.json")
        let paths = ["apps/web/dist", "apps/web/build"].map(f.path)
        try await ReclaimCheckpointStore.save(verifier.checkpoint(paths: paths), to: before)
        for path in paths { try FileManager.default.removeItem(atPath: path) }
        for roots in [[], [f.root.path]] {
            let report = try await verifier.verify(beforeFile: before.path, checkProjects: roots)
            #expect(report.affectedProjects?.map(\.projectPath) == [f.root.path])
            #expect(report.affectedProjects?.first?.brokenSymlinkCount == 1)
            #expect(report.affectedProjects?.first?.recoveryCommands == ["yarn install"])
        }
    }

    @Test func baselineSubtractsOldLinksAndOfflineNeverReadsProject() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let root = f.path("project")
        try f.write("project/tool")
        try f.write("project/package-lock.json")
        try f.link("project/old", to: "missing")
        try f.directory("project/node_modules")
        for index in 0..<22 { try f.link("project/node_modules/pkg-\(index)", to: "project/tool") }
        let before = f.root.appendingPathComponent("before.json"), after = f.root.appendingPathComponent("after.json")
        let baseline = await verifier.checkpoint(checkProjects: [root, root + "/."])
        #expect(baseline.projectBaselines?.map(\.projectPath) == [root])
        #expect(baseline.projectBaselines?.first?.existingBrokenLinks.map(\.linkPath) == [f.path("project/old")])
        try ReclaimCheckpointStore.save(baseline, to: before)
        let unchanged = try await verifier.verify(beforeFile: before.path)
        #expect(unchanged.affectedProjects == nil)
        try FileManager.default.removeItem(atPath: f.path("project/tool"))
        let live = try await verifier.verify(beforeFile: before.path)
        let affected = try #require(live.affectedProjects?.first)
        #expect(affected.brokenSymlinkCount == 22 && affected.sampleBrokenLinks.count == 20)
        let expected = (0..<22).map { f.path("project/node_modules/pkg-\($0)") }.sorted()
        #expect(affected.sampleBrokenLinks.map(\.linkPath) == Array(expected.prefix(20)))
        #expect(affected.recoveryCommands == ["npm ci"])
        try await ReclaimCheckpointStore.save(verifier.checkpoint(checkProjects: [root]), to: after)
        try FileManager.default.removeItem(atPath: root)
        try f.write("project/yarn.lock")
        let offline = ReclaimVerifier(volumeCollector: .init { _ in Issue.record("Unexpected live probe"); return [:] })
        let report = try await offline.verify(beforeFile: before.path, afterFile: after.path)
        let project = try #require(report.affectedProjects?.first)
        #expect(project.brokenSymlinkCount == 22 && project.sampleBrokenLinks == affected.sampleBrokenLinks)
        #expect(project.recoveryCommands.isEmpty && report.isComplete)
        await #expect(throws: (any Error).self) {
            try await offline.verify(beforeFile: before.path, afterFile: after.path, checkProjects: [root])
        }
    }

    @Test func recoveryCommandsAndPrecedence() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let cases: [([String], [String])] = [
            (["package.json"], ["npm install"]), (["package.json", "package-lock.json"], ["npm ci"]),
            (["yarn.lock"], ["yarn install"]), (["bun.lockb", "bun.lock"], ["bun install"]),
            (["Cargo.toml", "Package.swift"], ["cargo build", "swift package resolve"]),
            (["pyproject.toml"], ["Reinstall Python project dependencies"]),
            (["pyproject.toml", "requirements.txt"], ["python3 -m pip install -r requirements.txt"]),
            (["pyproject.toml", "requirements.txt", "uv.lock"], ["uv sync"]),
            (["package.json", "bun.lock", "pnpm-lock.yaml", "yarn.lock", "package-lock.json"],
             ["pnpm install", "npm ci", "yarn install", "bun install"])
        ]
        let roots = cases.indices.map { f.path("project-\($0)") }
        for (index, item) in cases.enumerated() {
            for file in item.0 { try f.write("project-\(index)/" + file) }
        }
        let before = f.root.appendingPathComponent("before.json")
        try await ReclaimCheckpointStore.save(verifier.checkpoint(checkProjects: roots), to: before)
        for index in cases.indices { try f.link("project-\(index)/link", to: "missing") }
        let report = try await verifier.verify(beforeFile: before.path)
        #expect(report.affectedProjects?.map(\.recoveryCommands) == cases.map { $0.1 })
    }

    @Test func symlinkRootIsNotTraversedAndMissingProjectsAreIncomplete() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.directory("real")
        try f.link("real/broken", to: "missing")
        try f.link("alias", to: "real")
        let before = f.root.appendingPathComponent("before.json")
        let baseline = await verifier.checkpoint(checkProjects: [f.path("alias") + "/", f.path("missing")])
        #expect(baseline.projectBaselines?.allSatisfy { !$0.isComplete && $0.existingBrokenLinks.isEmpty } == true)
        try ReclaimCheckpointStore.save(baseline, to: before)
        let report = try await verifier.verify(beforeFile: before.path)
        #expect(!report.isComplete && report.integrity.passed)
        #expect(report.affectedProjects?.count == 2)
    }
}
