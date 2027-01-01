import Foundation
@testable import SweepPkgCore
import Testing

struct P1CacheTests {
    private let idle = ProcessActivityChecker { _ in [:] }

    @Test func npxChecksEachRealDirectoryInOneSnapshot() async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let npx = ".npm/_npx/"
        for key in ["busy", "idle_1.2-3", "-option", "odd name", "中文"] {
            try f.write(npx + key + "/node_modules/tool/index.js")
        }
        try f.link(npx + "alias", to: npx + "busy")
        try f.write(npx + "not-a-directory")
        try f.write(".npm/_cacache/data")
        let busy = f.path(npx + "busy")
        let ready = f.path(npx + "idle_1.2-3")
        let doc = await confirmation("One process snapshot") { snapshot in
            let checker = ProcessActivityChecker { paths in
                snapshot()
                #expect(paths.contains(busy) && paths.contains(ready) && paths.contains(f.path(".npm/_cacache")))
                #expect(!paths.contains(f.path(npx + "alias")))
                return [busy: ["node (42)"]]
            }
            return CachesAnalyzer(homeDirectory: f.root.path, processChecker: checker).analyze()
        }
        #expect(doc.entries.count == 6)
        let active = try #require(doc.entries.first { $0.path == busy })
        #expect(active.safety == .caution && active.suggestedCommand == nil)
        #expect(active.reasons.contains { $0.contains("active process") && $0.contains("node (42)") })
        let entry = try #require(doc.entries.first { $0.path == ready })
        #expect(entry.name == "npx Cache (idle_1.2-3)" && entry.ecosystem == "npm" && entry.category == .packageCache)
        #expect(entry.safety == .safe && entry.suggestedCommand == "npm cache npx rm 'idle_1.2-3'")
        for unusual in doc.entries where unusual.path.hasPrefix(f.path(npx) + "/") && unusual.path != busy && unusual.path != ready {
            #expect(unusual.safety == .caution && unusual.suggestedCommand == nil)
            #expect(unusual.reasons.contains { $0.contains("identifier") })
        }
        let unknown = CachesAnalyzer(homeDirectory: f.root.path, processChecker: .init { _ in nil }).analyze()
        #expect(unknown.entries.count == 6)
        #expect(unknown.entries.allSatisfy { $0.safety == .caution && $0.suggestedCommand == nil })
    }

    @Test(arguments: [".npm", ".npm/_npx", ".local", ".local/share/pnpm/store"])
    func redirectedParentsAreSkipped(link: String) throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let target = link.hasPrefix(".npm") ? ".npm/_npx/key" : ".local/share/pnpm/store/v11"
        try f.write("elsewhere/" + target + "/data")
        try f.directory((link as NSString).deletingLastPathComponent)
        try f.link(link, to: "elsewhere/" + link)
        let doc = CachesAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: idle).analyze()
        #expect(doc.entries.isEmpty && !doc.warnings.isEmpty)
    }

    @Test(arguments: ["diagnostic-report.txt", "summary.json", "daemon.log"])
    func gradleRequiresCleanContentAndIdleProcesses(report: String) throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let temp = ".gradle/.tmp"
        try f.write(temp + "/download.tmp")
        try f.write(temp + "/jars/lib.jar")
        let analyzer = CachesAnalyzer(homeDirectory: f.root.path, processChecker: idle)
        let clean = try #require(analyzer.analyze().entries.first)
        #expect(clean.name == "Gradle Temp Files" && clean.ecosystem == "gradle" && clean.category == .packageCache)
        #expect(clean.safety == .safe && clean.suggestedCommand == "rm -rf " + shellQuote(f.path(temp)))
        let busy = CachesAnalyzer(homeDirectory: f.root.path, processChecker: .init { _ in [f.path(temp): ["gradle"]] })
        #expect(busy.analyze().entries.first?.safety == .caution)
        try f.write(temp + "/nested/" + report)
        let protected = try #require(analyzer.analyze().entries.first)
        #expect(protected.safety == .caution && protected.suggestedCommand == nil)
        #expect(protected.reasons.contains { $0.contains("protected content") })
    }

    @Test(arguments: [CachePlatform.macos, .linux])
    func platformCaches(platform: CachePlatform) throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let prefix = platform == .macos ? "Library/Caches/" : ".cache/"
        let rules = [("node-gyp", "node-gyp", "Node-gyp Cache"), ("electron", "electron", "Electron Cache"),
                     ("go-build", "go", "Go Build Cache")]
        for (dir, _, _) in rules { try f.write(prefix + dir + "/data") }
        let doc = CachesAnalyzer(homeDirectory: f.root.path, platform: platform, processChecker: idle).analyze()
        #expect(doc.entries.count == 3)
        for (dir, ecosystem, name) in rules {
            let path = f.path(prefix + dir)
            let entry = try #require(doc.entries.first { $0.path == path })
            #expect(entry.category == .packageCache && entry.name == name && entry.ecosystem == ecosystem)
            #expect(entry.safety == .safe)
            #expect(entry.suggestedCommand == (ecosystem == "go" ? "go clean -cache" : "rm -rf " + shellQuote(path)))
        }
    }
}

extension P1CacheTests {
    @Test(arguments: [CachePlatform.macos, .linux])
    func pnpmVersionsReplaceOnlyTheVersionedParent(platform: CachePlatform) async throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let store = platform == .macos ? "Library/pnpm/store" : ".local/share/pnpm/store"
        let legacy = CachesAnalyzer(homeDirectory: f.root.path, platform: platform, processChecker: idle, pnpmVersion: {
            Issue.record("No version probe needed")
            return nil
        })
        let missing = legacy.analyze(includeMissing: true).entries.filter { $0.ecosystem == "pnpm" }
        #expect(missing.count == 1 && missing.first?.exists == false)
        try f.write(store + "/flat/file")
        try f.write(store + "/v0/file")
        try f.write(store + "/v12-rc/file")
        try f.link(store + "/v9", to: store + "/flat")
        let flat = legacy.analyze()
        #expect(flat.entries.count == 1 && flat.entries.first?.name == "pnpm Store")
        #expect(flat.entries.first?.suggestedCommand == "pnpm store prune")
        for version in ["v10", "v11"] { try f.write(store + "/" + version + "/files/data") }
        #expect(legacy.analyze(categoryFilter: .aiData).entries.isEmpty)
        let doc = await confirmation("One version probe") { probe in
            CachesAnalyzer(homeDirectory: f.root.path, platform: platform, processChecker: idle, pnpmVersion: {
                probe()
                return CacheCatalog.pnpmMajor("11.25.0\n")
            }).analyze(includeMissing: true)
        }
        let stores = doc.entries.filter { $0.ecosystem == "pnpm" }
        #expect(stores.map(\.name) == ["pnpm Store (v11)", "pnpm Store (v10)"])
        let current = try #require(stores.first)
        #expect(current.safety == .safe && current.suggestedCommand == "pnpm store prune")
        #expect(current.reasons.contains("Matches active pnpm v11"))
        let old = try #require(stores.last)
        #expect(old.safety == .caution && old.suggestedCommand == nil)
        #expect(old.reasons.contains("Store version v10 does not match active pnpm v11; 'pnpm store prune' will not prune this directory"))
        #expect(doc.summary.totalBytes == current.sizeBytes + old.sizeBytes)
        let unknown = CachesAnalyzer(homeDirectory: f.root.path, platform: platform, processChecker: idle, pnpmVersion: { nil }).analyze()
        #expect(unknown.entries.count == 2)
        for entry in unknown.entries {
            #expect(entry.safety == .caution && entry.suggestedCommand == nil)
            #expect(entry.reasons.contains("Cannot verify active pnpm version for store " + (entry.path as NSString).lastPathComponent))
        }
        let busy = ProcessActivityChecker { _ in [current.path: ["pnpm"]] }
        let blocked = CachesAnalyzer(homeDirectory: f.root.path, platform: platform, processChecker: busy, pnpmVersion: { 11 }).analyze()
        #expect(blocked.summary.safeBytes == 0 && blocked.entries.allSatisfy { $0.suggestedCommand == nil })
    }

    @Test func diskInheritsTheWholeCacheDecision() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        for dir in [".npm/_npx/busy", ".npm/_npx/idle"] {
            try f.write(dir + "/package.json")
            try f.write(dir + "/node_modules/tool/index.js")
        }
        try f.write(".gradle/.tmp/diagnostic-report.txt")
        try f.write(".local/share/pnpm/store/v10/files/old")
        try f.write(".local/share/pnpm/store/v11/files/new")
        let checker = ProcessActivityChecker { _ in [f.path(".npm/_npx/busy"): ["node"]] }
        let caches = CachesAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: checker, pnpmVersion: { 11 }).analyze()
        let disk = DiskTreeAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: checker,
                                    volumeCollector: .init { _ in [:] }, pnpmVersion: { 11 })
        let home = try disk.analyze(targetPath: f.root.path, maxDepth: 8, minPercent: 0)
        func flatten(_ node: DiskTreeNode) -> [DiskTreeNode] { [node] + (node.children ?? []).flatMap(flatten) }
        let nodes = Dictionary(uniqueKeysWithValues: flatten(home.root).map { ($0.path, $0) })
        #expect(caches.entries.count == 5 && caches.summary.safeCount == 2)
        #expect(home.summary.reclaimableBytes == caches.summary.safeBytes)
        for entry in caches.entries {
            let node = try #require(nodes[entry.path])
            let root = try disk.analyze(targetPath: entry.path, maxDepth: 0).root
            for candidate in [root, node] {
                #expect(candidate.category == .packageCache && candidate.safety == entry.safety)
                #expect(candidate.reclaimableBytes == (entry.safety == .safe ? entry.sizeBytes : 0))
            }
        }
        let subtree = try disk.analyze(targetPath: f.path(".npm/_npx/busy/node_modules"))
        #expect(subtree.root.safety == .caution && subtree.summary.reclaimableBytes == 0)
    }

    @Test func sharedHardlinksBelongToCautionEvenWhenSafePathsSortFirst() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        let npx = ".npm/_npx/aaa"
        let old = ".local/share/pnpm/store/v12"
        let active = ".local/share/pnpm/store/v11"
        try f.write(npx + "/shared", bytes: 65536)
        for dir in [old, active] {
            try f.write(dir + "/data")
            try f.link(dir + "/shared", to: npx + "/shared", symbolic: false)
        }
        try f.write(npx + "/data")
        let doc = CachesAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: idle, pnpmVersion: { 11 }).analyze()
        let shared = try f.allocated(npx + "/shared")
        let safe = DiskFootprint.bytes(at: f.path(npx)) + DiskFootprint.bytes(at: f.path(active)) - shared * 2
        #expect(doc.summary.safeBytes == safe)
        #expect(doc.summary.cautionBytes == DiskFootprint.bytes(at: f.path(old)))
        let tree = try DiskTreeAnalyzer(homeDirectory: f.root.path, platform: .linux, processChecker: idle,
                                        volumeCollector: .init { _ in [:] }, pnpmVersion: { 11 }).analyze(targetPath: f.root.path)
        #expect(tree.summary.reclaimableBytes == safe)
        #expect(!tree.spaceAccounting.confidenceReasons.contains { $0.contains("Selected files changed") })
    }
}

extension P1CacheTests {
    @Test func emptyNpxEntriesRespectIncludeMissing() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        try f.directory(".npm/_npx/key")
        let analyzer = CachesAnalyzer(homeDirectory: f.root.path, processChecker: idle)
        let path = f.path(".npm/_npx/key")
        let entry = try #require(analyzer.analyze(includeMissing: true).entries.first { $0.path == path })
        #expect(entry.exists && entry.sizeBytes == DiskFootprint.bytes(at: path))
        #expect(analyzer.analyze().entries.isEmpty == (entry.sizeBytes == 0))
    }

    @Test func incompleteScansOverrideIdleAndVersionMatch() throws {
        let f = try DiskAnalysisFixture()
        defer { try? FileManager.default.removeItem(at: f.root) }
        for directory in [".npm/_npx/key", ".local/share/pnpm/store/v11", ".gradle/.tmp"] {
            try f.directory(directory)
        }
        let catalog = CacheCatalog(homeDirectory: f.root.path, platform: .linux)
        var warnings = Set<String>()
        let rules = catalog.resolvedRules(pnpmVersion: { 11 }, warnings: &warnings) { _, _ in true }
        let incomplete = ContentProtectionScanner.scan(at: f.path("missing"))
        #expect(!incomplete.isComplete)
        let units = rules.filter(\.isCacheUnit)
        #expect(units.count == 3)
        for rule in units {
            let result = rule.assessment(processes: [], complete: false, protection: incomplete)
            #expect(result.grade == .caution && result.reasons.contains("Incomplete measurement"))
        }
        let gradle = try #require(units.first { $0.ecosystem == "gradle" })
        let result = gradle.assessment(processes: [], complete: true, protection: incomplete)
        #expect(result.grade == .caution && result.reasons.contains("Content scan incomplete"))
    }
}
