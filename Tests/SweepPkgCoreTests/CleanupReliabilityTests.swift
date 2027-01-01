import Foundation
@testable import SweepPkgCore
import Testing

struct CleanupReliabilityTests {
    private func write(_ relative: String, in root: URL, text: String = "payload") throws {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: false, encoding: .utf8)
    }

    @Test func trackedAssetsDoNotMaskIgnoredOrUntrackedEvidence() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try write(".gitignore", in: f.repo, text: "out/\n")
        try write("apps/desktop/icons/icon.png", in: f.repo)
        try write("docs/handoff-A.md", in: f.repo)
        try await f.run("add", ".")
        try await f.run("commit", "-m", "tracked assets")
        let clean = try await f.linked("clean")
        let ignored = try await f.linked("ignored")
        let untracked = try await f.linked("untracked")
        let evidence = "out/p1-1b-doctor/evidence.json"
        try write(evidence, in: ignored)
        try write("evidence.json", in: untracked)
        let analyzer = WorktreeAnalyzer(gitPath: f.git, processChecker: .init { _ in [:] })
        let doc = await analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, now: Date().addingTimeInterval(15 * 86_400))
        let tree = try #require(doc.worktrees.first { $0.path == clean.path })
        #expect(tree.isMerged == true && tree.staleDays == 15 && tree.isDirty == false)
        #expect(tree.safety == .safe && tree.protectedFindings == [])
        #expect(tree.sizeBytes == DiskFootprint.bytes(at: clean.path))
        for (url, path, dirty) in [(ignored, evidence, 0), (untracked, "evidence.json", 1)] {
            let record = try #require(doc.worktrees.first { $0.path == url.path })
            #expect(record.safety == .protected && record.suggestedCommand == nil)
            #expect(record.dirtyFileCount == dirty && record.ignoredEntryCount == 1 - dirty)
            #expect(record.protectedFindings?.map(\.relativePath) == [path])
            #expect(record.protectedFindings?.map(\.kind) == [.acceptanceEvidence])
        }
    }

    @Test func ignoredEvidenceAndRecentDescendantsBlockRemoval() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try write(".gitignore", in: f.repo, text: "out/\ntarget/\n*.private\n")
        try await f.run("add", ".gitignore")
        try await f.run("commit", "-m", "ignore generated files")
        let evidence = try await f.linked("evidence")
        let files = ["out/p1-1b-doctor/evidence.json", "out/p1-1b-validation/summary.json", "out/logs/acceptance.log"]
        for file in files { try write(file, in: evidence) }
        let unknown = try await f.linked("unknown")
        try write("local notes.private", in: unknown)
        let clean = try await f.linked("clean")
        let recent = try await f.linked("recent")
        let object = "target/debug/deps/compiled.o"
        for tree in [clean, recent] { try write(object, in: tree) }
        let now = Date().addingTimeInterval(15 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: recent.appendingPathComponent(object).path)

        let doc = await f.analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, now: now)
        func record(_ url: URL) throws -> WorktreeRecord { try #require(doc.worktrees.first { $0.path == url.path }) }
        let protected = try record(evidence)
        #expect(protected.isMerged == true && protected.isDirty == false && protected.staleDays == 15)
        #expect(protected.safety == .protected && protected.suggestedCommand == nil)
        #expect(protected.ignoredEntryCount == 1 && protected.isScanComplete == true)
        #expect(protected.protectedFindings?.map(\.relativePath) == files.sorted())
        #expect(protected.protectedFindings?.allSatisfy { $0.kind == .acceptanceEvidence } == true)
        let caution = try record(unknown)
        #expect(caution.protectedFindings?.first?.kind == .unclassifiedIgnored)
        #expect(caution.safety == .caution && caution.suggestedCommand == nil && caution.isDirty == false)
        let rebuildable = try record(clean)
        #expect(rebuildable.safety == .safe && rebuildable.suggestedCommand != nil)
        let unavailable = WorktreeAnalyzer(gitPath: f.git, processChecker: .init { _ in nil })
        let uncertain = await unavailable.analyze(roots: [f.repo.path], includeAIRoots: false, now: now)
        let unconfirmed = try #require(uncertain.worktrees.first { $0.path == clean.path })
        #expect(unconfirmed.safety == .caution && unconfirmed.suggestedCommand == nil)
        let live = try record(recent)
        #expect(live.safety == .caution && live.staleDays == 0 && live.suggestedCommand == nil)
    }

    @Test func protectedArtifactsNeverContributeSafeBytes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["Makefile", "out/logs/run.log", "out/p1/evidence.json", "out/nested/Package.swift",
                     "out/nested/.build/debug/tool", "Cargo.toml", "target/debug/disk.img", "target/qa/evidence.json",
                     "CMakeLists.txt", "build/ios/SourcePackages/library/.git/config"] {
            try write(path, in: root)
        }
        let doc = ArtifactsAnalyzer().analyze(roots: [root.path], staleDaysThreshold: 0)
        #expect(doc.artifacts.count == 3 && doc.summary.safeBytes == 0)
        #expect(doc.summary.protectedCount == 3 && doc.summary.cautionBytes == 0)
        #expect(doc.summary.protectedBytes == doc.summary.totalBytes)
        for item in doc.artifacts {
            #expect(item.safety == .protected && item.suggestedCommand == nil)
            let kinds = Set(try #require(item.protectedFindings).map(\.kind))
            switch item.kind {
            case "rust_target": #expect(kinds == [.diskImage, .acceptanceEvidence])
            case "project_out": #expect(kinds == [.acceptanceEvidence])
            case "project_build": #expect(kinds == [.nestedGitRepo])
            default: Issue.record("Unexpected artifact")
            }
            let disk = try DiskTreeAnalyzer().analyze(targetPath: item.path, maxDepth: 0, staleDaysThreshold: 0)
            #expect(disk.root.safety == .protected && disk.summary.reclaimableBytes == 0)
        }
        let disk = try DiskTreeAnalyzer().analyze(targetPath: root.path, staleDaysThreshold: 0)
        #expect(disk.summary.reclaimableBytes == 0)
        #expect(disk.byCategory.allSatisfy { $0.reclaimableBytes == 0 })
    }

    @Test func gitOperationsAndProcessActivityRequireReview() async throws {
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let merge = try await f.linked("merge")
        let rebase = try await f.linked("rebase")
        let busy = try await f.linked("busy")
        let head = try await f.run("rev-parse", "HEAD")
        try write(".git/worktrees/merge/MERGE_HEAD", in: f.repo, text: head + "\n")
        try FileManager.default.createDirectory(at: f.repo.appendingPathComponent(".git/worktrees/rebase/rebase-merge"),
                                                withIntermediateDirectories: false)
        let checker = ProcessActivityChecker { _ in [busy.path: ["editor"]] }
        let doc = await WorktreeAnalyzer(processChecker: checker).analyze(roots: [f.repo.path], includeAIRoots: false,
                                                                         staleDaysThreshold: 0)
        for tree in [merge, rebase, busy] {
            let item = try #require(doc.worktrees.first { $0.path == tree.path })
            #expect(item.safety == .caution && item.suggestedCommand == nil)
            if tree == busy {
                #expect(item.activeProcessCount == 1 && item.reasons.contains { $0.contains("editor") })
            } else {
                #expect(item.activeGitOperation == (tree == merge ? "MERGE_HEAD" : "rebase-merge"))
            }
        }
    }

    @Test func incompleteChecksFailClosed() async throws {
        struct TruncatedStatus: CommandRunning {
            func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
                if arguments.contains("status") {
                    return .init(exitCode: 0, terminationStatus: 0, stdout: Data(), stderr: Data(), stdoutTruncated: true,
                                 stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit)
                }
                return await ProcessRunner().run(executable: executable, arguments: arguments, environment: environment)
            }
        }
        let f = try await GitFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let linked = try await f.linked("clean")
        let incomplete = WorktreeAnalyzer(runner: TruncatedStatus(), processChecker: .init { _ in [:] })
        let unknown = WorktreeAnalyzer(processChecker: .init { _ in nil })
        for analyzer in [incomplete, unknown] {
            let doc = await analyzer.analyze(roots: [f.repo.path], includeAIRoots: false, staleDaysThreshold: 0)
            let tree = try #require(doc.worktrees.first { $0.path == linked.path })
            #expect(tree.safety == .caution && tree.suggestedCommand == nil)
            if tree.activeProcessCount == nil {
                #expect(tree.isScanComplete == true && tree.reasons.contains { $0.contains("Cannot verify active") })
            } else {
                #expect(tree.isScanComplete == false && tree.ignoredEntryCount == nil)
                #expect(tree.protectedFindings?.first?.kind == .incompleteScan)
            }
        }
        let missing = ContentProtectionScanner.scan(at: f.root.path + "/missing")
        #expect(!missing.isComplete && missing.findings.first?.kind == .incompleteScan)
    }

    @Test func ordinaryDependenciesAreRebuildableButEvidenceStillWins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["package.json", "pnpm-lock.yaml", "node_modules/pkg/README.md", "node_modules/pkg/package.json",
                     "node_modules/pkg/assets/icon.png", "node_modules/pkg/validation.js", "node_modules/pkg/meta.json"] {
            try write(path, in: root)
        }
        let now = Date().addingTimeInterval(15 * 86_400)
        let doc = ArtifactsAnalyzer().analyze(roots: [root.path], now: now)
        let node = try #require(doc.artifacts.first)
        #expect(node.safety == .safe && node.suggestedCommand != nil && node.protectedFindingCount == 0)
        try write("node_modules/pkg/evidence.json", in: root)
        let changed = ArtifactsAnalyzer().analyze(roots: [root.path], now: now)
        #expect(changed.artifacts.first?.safety == .protected)
        let disk = try DiskTreeAnalyzer().analyze(targetPath: node.path, now: now)
        #expect(disk.root.safety == .protected && disk.summary.reclaimableBytes == 0)
    }

    @Test func scannerSkipsSymlinksAndCapsSamplesWithoutLosingRisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["outside/evidence.json", "tree/.git", "tree/.local/notes.bin", "tree/sub/.git",
                     "tree/build/sample.mov", "tree/target/sample.qcow2", "tree/.build/debug/validation.o"] {
            try write(path, in: root)
        }
        let tree = root.appendingPathComponent("tree")
        let link = tree.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("outside"))
        #expect(ContentProtectionScanner.scan(at: link.path + "/").totalCount == 0)
        let local = [".local/", "build/sample.mov", "target/"]
        let scan = ContentProtectionScanner.scan(at: tree.path, worktree: true, untrackedPaths: local)
        #expect(scan.isComplete && scan.totalCount == 4)
        #expect(scan.findings.map(\.kind) == [.localHandoff, .mediaArtifact, .nestedGitRepo, .diskImage])
        let ignored = (1...25).map { "!\($0)" }
        let fallback = ContentProtectionScanner.scan(at: tree.path, worktree: true, ignoredPaths: nil)
        #expect(!fallback.isComplete && fallback.totalCount == 5)
        let capped = ContentProtectionScanner.scan(at: tree.path, worktree: true, ignoredPaths: ignored, untrackedPaths: local)
        #expect(capped.hasProtectedContent && capped.totalCount == 29 && capped.isComplete)
        #expect(capped.findings.map(\.relativePath) == Array(ignored.sorted().prefix(20)))
    }

    @Test func profileAndBusyCacheNeverOfferRemoval() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = ".cache/codex-runtimes"
        let profile = ".gemini/antigravity-browser-profile"
        try write(runtime + "/bin/tool", in: root)
        try write(profile + "/Preferences", in: root)
        let path = try #require(canonicalPath(root.appendingPathComponent(runtime).path))
        let checker = ProcessActivityChecker { _ in [path: ["codex"]] }
        let doc = CachesAnalyzer(homeDirectory: root.path, processChecker: checker).analyze()
        #expect(doc.entries.count == 2 && doc.summary.safeBytes == 0)
        let browser = try #require(doc.entries.first { $0.name == "Antigravity Browser Profile" })
        #expect(browser.category == .aiData && browser.safety == .caution && browser.suggestedCommand == nil)
        let entry = try #require(doc.entries.first { $0.path == path })
        #expect(entry.activeProcessCount == 1 && entry.reasons.contains { $0.contains("codex") })
        #expect(entry.safety == .caution && entry.suggestedCommand == nil)
        let unknown = CachesAnalyzer(homeDirectory: root.path, processChecker: .init { _ in nil }).analyze()
        #expect(unknown.entries.allSatisfy { $0.safety == .caution && $0.suggestedCommand == nil })
        let disk = DiskTreeAnalyzer(homeDirectory: root.path, processChecker: checker)
        for directory in [runtime, runtime + "/bin", profile] {
            let result = try disk.analyze(targetPath: root.appendingPathComponent(directory).path)
            #expect(result.root.safety == .caution && result.summary.reclaimableBytes == 0)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWEEPPKG_SCOPED_TESTS"] != "1",
                   "Host integration needs a machine-wide open-file listing."))
    func systemCheckerFindsOpenFilesUnderUnicodePaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("占用 " + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = ".cache/codex-runtimes/bin/runtime"
        try write(file, in: root)
        let handle = try FileHandle(forReadingFrom: root.appendingPathComponent(file))
        defer { try? handle.close() }
        let doc = CachesAnalyzer(homeDirectory: root.path).analyze()
        let entry = try #require(doc.entries.first)
        #expect(entry.safety == .caution && entry.suggestedCommand == nil)
        #expect(entry.activeProcesses?.contains { $0.contains("(\(ProcessInfo.processInfo.processIdentifier))") } == true)
    }
}

extension CleanupReliabilityTests {
    @Test func swiftBuildOutputMapsAreNotEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for dir in ["Intermediates.noindex", "Products", "XCBuildData"] {
            try write(".build/out/\(dir)/Demo.build/Debug/OutputFileMap.json", in: root)
        }
        for path in [root.path, root.path + "/.build", root.path + "/.build/out"] {
            #expect(ContentProtectionScanner.scan(at: path).findings.isEmpty)
        }
        for path in ["out/Products/map.json", ".build/out/other/map.json", ".build/out/Products/out/map.json",
                     ".build/out/Products/report.json", ".build/out/XCBuildData/disk.img", ".build/out/Products/.git/config"] {
            try write(path, in: root)
        }
        let findings = ContentProtectionScanner.scan(at: root.path).findings
        #expect(findings.filter { $0.kind == .acceptanceEvidence }.count == 4)
        #expect(findings.contains { $0.kind == .nestedGitRepo })
        #expect(findings.contains { $0.kind == .diskImage })
    }
}
