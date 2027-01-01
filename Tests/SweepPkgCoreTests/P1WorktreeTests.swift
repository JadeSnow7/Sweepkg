import Foundation
@testable import SweepPkgCore
import Testing

struct P1WorktreeTests {
    private let idle = ProcessActivityChecker { _ in [:] }
    private var later: Date { Date().addingTimeInterval(30 * 86_400) }

    private func write(_ path: String, in root: URL, text: String = "payload") throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func reclaim(_ f: GitFixture, checker: ProcessActivityChecker? = nil) -> ReclaimAnalyzer {
        let home = f.root.path + "/home"
        return .init(worktreeAnalyzer: .init(gitPath: f.git, homeDirectory: home, processChecker: checker ?? idle),
                     cachesAnalyzer: .init(homeDirectory: home, processChecker: idle), volumeCollector: .init { _ in [:] })
    }

    @Test func protectedTreeCountsOnlyItsOwnFootprint() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("keep")
        for path in ["out/evidence.json", "package.json", "pnpm-lock.yaml", "node_modules/pkg/main.js"] {
            try write(path, in: tree)
        }
        let analyzer = reclaim(f)
        let now = later
        let doc = await analyzer.analyze(roots: [f.root.path], includePackages: false, now: now)
        #expect(doc.items.map(\.path) == [tree.path])
        let item = try #require(doc.items.first)
        #expect(item.source == .worktree && item.safety == .protected && item.suggestedCommand == nil)
        let option = try #require(item.partialOptions?.first)
        #expect(item.partialOptions?.count == 1 && option.path == tree.path + "/node_modules")
        #expect(option.safety == .safe && option.suggestedCommand == "rm -rf " + shellQuote(option.path))
        #expect(option.sizeBytes == DiskFootprint.bytes(at: option.path) && option.sizeBytes > 0)
        #expect(doc.summary.partialSafeCount == 1 && doc.summary.partialSafeBytes == option.sizeBytes)
        #expect(doc.summary.protectedCount == 1 && doc.summary.protectedBytes == item.sizeBytes)
        #expect(doc.summary.safeCount == 0 && doc.summary.safeBytes == 0)
        #expect(doc.summary.cautionCount == 0 && doc.summary.cautionBytes == 0)
        #expect(doc.summary.totalBytes == item.sizeBytes && item.sizeBytes == DiskFootprint.bytes(at: tree.path))
        #expect(doc.spaceAccounting.footprintBytes == item.sizeBytes && doc.spaceAccounting.safeFootprintBytes == 0)
        #expect(doc.bySource.first?.cautionBytes == 0 && doc.byCategory.first?.safeBytes == 0)
        let filtered = await analyzer.analyze(roots: [f.root.path], includePackages: false, onlySafe: true, now: now)
        #expect(filtered.items.isEmpty && filtered.summary == doc.summary)
        let json = String(decoding: try JSONEncoder().encode(doc), as: UTF8.self)
        #expect(!json.contains("preservedPaths") && doc.schemaVersion == 2)
    }

    @Test func zeroByteArtifactsAndSiblingsAreNotPartialOptions() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("empty")
        for file in ["package.json", "pnpm-lock.yaml", "Cargo.toml", "target/summary.json", "target/debug/data"] {
            try write(file, in: tree)
        }
        let empty = [tree.path + "/node_modules", tree.path + "/target/release"]
        for path in empty { try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
        let doc = await reclaim(f).analyze(roots: [f.repo.path], minBytes: 0, includePackages: false, now: later)
        let options = try #require(doc.items.first?.partialOptions)
        // Some filesystems allocate blocks for empty directories.
        let allocated = empty.filter { DiskFootprint.bytes(at: $0) > 0 }
        #expect(Set(options.map(\.path)) == Set(allocated + [tree.path + "/target/debug"]))
        #expect(options.allSatisfy { $0.sizeBytes > 0 })
    }

    @Test func mixedBuildKeepsSourcePackagesAndOnlyOffersCleanSiblings() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("vela")
        for path in ["app/build.gradle", "app/build/ios/SourcePackages/lib/.git/config",
                     "app/build/ios/Debug-iphoneos/app.o", "app/build/intermediates/cache.bin"] {
            try write(path, in: tree)
        }
        let build = tree.path + "/app/build"
        let doc = await reclaim(f).analyze(roots: [f.repo.path], includeAIRoots: false, includePackages: false, now: later)
        #expect(doc.items.map(\.path) == [tree.path])
        let options = try #require(doc.items.first?.partialOptions)
        #expect(options.map(\.path).sorted() == [build + "/intermediates", build + "/ios/Debug-iphoneos"])
        for option in options {
            #expect(option.preservedPaths == [build + "/ios/SourcePackages"])
            #expect(option.safety == .safe && option.suggestedCommand == "rm -rf " + shellQuote(option.path))
            #expect(option.sizeBytes == DiskFootprint.bytes(at: option.path))
        }
        #expect(doc.summary.partialSafeCount == 2 && doc.summary.totalBytes == DiskFootprint.bytes(at: tree.path))
        let minimum = try #require(options.map(\.sizeBytes).max()) + 1
        let filtered = await reclaim(f).analyze(roots: [f.repo.path], minBytes: minimum, includePackages: false, now: later)
        #expect(filtered.items.isEmpty)
    }

    @Test func mixedOutputRetainsProtectionContextBeyondSampleLimit() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("output")
        for path in ["Makefile", "out/logs/session/run.txt", "out/binaries/tool", "out/checkout/.git/config",
                     "out/checkout/src/program.swift", "out/archive.sparsebundle/bands/data"] {
            try write(path, in: tree)
        }
        for index in 0..<21 { try write("out/a/evidence-\(index).json", in: tree) }
        try FileManager.default.createSymbolicLink(atPath: tree.path + "/out/link", withDestinationPath: "binaries")
        let doc = await reclaim(f).analyze(roots: [f.repo.path], includePackages: false, now: later)
        let options = try #require(doc.items.first?.partialOptions)
        #expect(options.map(\.path) == [tree.path + "/out/binaries"])
        #expect(options.first?.preservedPaths?.contains(tree.path + "/out/logs/session") == true)
    }

    @Test func activeUnknownAndRecentOptionsHaveNoCommand() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let tree = try await f.linked("busy")
        for path in ["package.json", "pnpm-lock.yaml", "node_modules/pkg/main.js", "Cargo.toml",
                     "target/qa/evidence.json", "target/debug/tool", "target/release/tool"] {
            try write(path, in: tree)
        }
        let checker = ProcessActivityChecker { _ in
            [tree.path + "/target/debug": ["compiler"], tree.path + "/node_modules": ["node"]]
        }
        let doc = await reclaim(f, checker: checker).analyze(roots: [f.repo.path], includePackages: false, now: later)
        let options = try #require(doc.items.first?.partialOptions)
        #expect(options.count == 3 && options.first?.path == tree.path + "/target/release")
        #expect(options.first?.safety == .safe && doc.summary.partialSafeCount == 1)
        for option in options.dropFirst() {
            #expect(option.safety == .caution && option.suggestedCommand == nil)
            #expect(option.reasons.contains { $0.contains("active process") })
        }
        for (activity, now) in [(idle, Date()), (ProcessActivityChecker { _ in nil }, later)] {
            let review = await reclaim(f, checker: activity).analyze(roots: [f.repo.path], includePackages: false, now: now)
            let partials = try #require(review.items.first?.partialOptions)
            #expect(partials.count == 3 && partials.allSatisfy { $0.safety == .caution && $0.suggestedCommand == nil })
            #expect(review.summary.partialSafeCount == nil && review.summary.partialSafeBytes == nil)
        }
    }

    @Test func mainAndLockedArtifactsStayTopLevelAndSafeTreeDoesNotAddPartialBytes() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try write(".gitignore", in: f.repo, text: ".build/\n")
        try write("Package.swift", in: f.repo)
        try await f.run("add", ".")
        try await f.run("commit", "-m", "Swift project")
        let locked = try await f.linked("locked")
        try await f.run("worktree", "lock", locked.path)
        let tree = try await f.linked("safe")
        for root in [f.repo, locked, tree] { try write(".build/debug/app", in: root) }
        let doc = await reclaim(f).analyze(roots: [f.root.path], includePackages: false, now: later)
        #expect(Set(doc.items.compactMap(\.path)) == [f.repo.path + "/.build", locked.path + "/.build", tree.path])
        let item = try #require(doc.items.first { $0.source == .worktree })
        #expect(item.safety == .safe && item.partialOptions?.first?.safety == .safe)
        #expect(doc.summary.safeBytes == doc.items.reduce(0) { $0 + $1.sizeBytes })
        let json = String(decoding: try JSONEncoder().encode(doc.summary), as: UTF8.self)
        #expect(!json.contains("protected") && !json.contains("partialSafe"))
    }

    private func orphan(_ name: String, in root: URL, repo: String = "former") throws -> URL {
        let tree = root.appendingPathComponent(name)
        try write(".git", in: tree, text: "gitdir: \(root.path)/\(repo)/.git/worktrees/\(name)\n")
        try write("src/common", in: tree)
        try write("src/.DS_Store", in: tree, text: name)
        try FileManager.default.createSymbolicLink(atPath: tree.path + "/loop", withDestinationPath: ".")
        return tree
    }

    @Test func aiWorktreesOutsideRootOwnOnlyTheirInnermostArtifacts() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let root = f.root.appendingPathComponent("home/.t3/worktrees")
        let outer = try orphan("outer", in: root)
        let inner = try orphan("inner", in: outer, repo: "other")
        for tree in [outer, inner] {
            try write("package.json", in: tree)
            try write("pnpm-lock.yaml", in: tree)
            try write("node_modules/pkg/main.js", in: tree)
        }
        let doc = await reclaim(f).analyze(roots: [f.repo.path], includePackages: false, now: later)
        #expect(doc.items.count == 2 && doc.summary.partialSafeCount == 2)
        for item in doc.items {
            let path = try #require(item.path)
            #expect(item.partialOptions?.map(\.path) == [path + "/node_modules"])
        }
    }

    @Test func largestOrphanClusterWinsAndCountsDifferences() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let root = f.root.appendingPathComponent("home/.t3/worktrees")
        let divergent = try orphan("a", in: root)
        let baseline = try orphan("b", in: root)
        let identical = try orphan("c", in: root)
        let unrelated = try orphan("d", in: root, repo: "other")
        for tree in [baseline, identical, divergent] {
            let changed = tree == divergent
            try write("src/value", in: tree, text: changed ? "same length" : "same LENGTH")
            try write(changed ? "added" : "removed", in: tree)
            try FileManager.default.createSymbolicLink(atPath: tree.path + "/broken", withDestinationPath: changed ? "x" : "y")
        }
        try write(".DS_Store", in: identical)
        let doc = await WorktreeAnalyzer(homeDirectory: f.root.path + "/home", processChecker: idle)
            .analyze(roots: [f.repo.path])
        func analysis(_ tree: URL) throws -> WorktreeDuplicateAnalysis {
            let record = try #require(doc.worktrees.first { $0.path == tree.path })
            #expect(record.safety == .caution && record.suggestedCommand == nil && record.reasons.count >= 2)
            return try #require(record.duplicateAnalysis)
        }
        let original = try analysis(baseline)
        #expect(original.relation == .canonical && original.comparedWithPath == nil && original.isComplete)
        let copy = try analysis(identical)
        #expect(copy.groupId == original.groupId && copy.comparedWithPath == baseline.path)
        #expect(copy.relation == .identical && copy.matchedFileCount == 3 && copy.matchedSymlinkCount == 2)
        #expect(copy.differingEntryCount == 0 && copy.isComplete)
        let changed = try analysis(divergent)
        #expect(changed.relation == .divergent && changed.comparedWithPath == baseline.path)
        #expect(changed.matchedFileCount == 1 && changed.matchedSymlinkCount == 1 && changed.differingEntryCount == 4)
        let singleton = try #require(doc.worktrees.first { $0.path == unrelated.path })
        #expect(singleton.duplicateAnalysis == nil)
        let json = String(decoding: try JSONEncoder().encode(singleton), as: UTF8.self)
        #expect(!json.contains("duplicateAnalysis"))
    }

    @Test func unreadableOrphanNeverMatchesAndTieBreaksByPath() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let root = f.root.appendingPathComponent("copies")
        let unreadable = try orphan("a", in: root)
        let baseline = try orphan("b", in: root)
        let changed = try orphan("c", in: root)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path + "/src/common")
        try write("src/.git/config", in: changed)
        let doc = await WorktreeAnalyzer(processChecker: idle).analyze(roots: [root.path], includeAIRoots: false, maxDepth: 1)
        #expect(doc.warnings.contains { $0.contains(unreadable.path) })
        let incomplete = try #require(doc.worktrees.first { $0.path == unreadable.path }?.duplicateAnalysis)
        #expect(incomplete.relation == .incomplete && !incomplete.isComplete && incomplete.comparedWithPath == nil)
        #expect(doc.worktrees.first { $0.path == baseline.path }?.duplicateAnalysis?.relation == .canonical)
        #expect(doc.worktrees.first { $0.path == changed.path }?.duplicateAnalysis?.relation == .divergent)
    }
}
