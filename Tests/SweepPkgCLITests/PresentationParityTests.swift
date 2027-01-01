import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing

/// Exercise the installed shape of the CLI in a child process. The other consumer gets
/// typed documents from Core directly, without decoding CLI output or invoking its runner.
struct PresentationParityTests {
    private func assertFields(
        _ fields: [String], from result: CLIResult, match typed: some Encodable, status: Int32 = 0, legacy: Bool = false
    ) throws {
        #expect(result.status == status, "\(result.stderr)")
        let json = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8))
        let envelope = try #require(json as? [String: Any])
        let cli = try #require(legacy ? envelope : envelope["document"] as? [String: Any])
        let encoded = try JSONSerialization.jsonObject(with: SweepPkgJSON.encode(typed))
        let expected = try #require(encoded as? [String: Any])
        for field in fields {
            let actual = try #require(cli[field] as? NSObject, "Missing \(field) in CLI report")
            let reference = try #require(expected[field] as? NSObject, "Missing \(field) in projection")
            #expect(actual.isEqual(reference), "Unexpected difference in \(field)")
        }
    }

    @Test func projectAndTreePreserveAccountingNavigationAndPartialResults() throws {
        let f = try CLIFixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: f.directory) }
        let root = f.directory.appendingPathComponent("fixture 项目")
        let cache = root.appendingPathComponent(".pytest_cache")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("[project]\nname='fixture'".utf8).write(to: root.appendingPathComponent("pyproject.toml"))
        let file = cache.appendingPathComponent("one")
        try Data(repeating: 42, count: 65_536).write(to: file)
        try fm.linkItem(at: file, to: root.appendingPathComponent("source.swift"))

        let inventory = InventoryProjection(try ProjectSpaceInspector().inventory(root: root.path))
        let scan = ["agent", "scan", "--root", root.path]
        let fields = ["resources", "spaceAccounting", "sharedFiles", "coverage", "gaps", "summary"]
        try assertFields(fields, from: f.run(scan), match: inventory.report.document)
        try assertFields(fields, from: f.run(["project", "size", root.path, "--root", root.path, "--json"]),
                         match: inventory.report.document, legacy: true)
        #expect(inventory.accounting.pathBytes > inventory.accounting.footprintBytes)
        let row = try #require(inventory.rows.first { $0.category == "cache" })
        #expect(inventory.groups(for: row.resourceID).map(\.id).contains(row.id))
        #expect(inventory.groups(for: "unknown").isEmpty)

        let disk = DiskTreeAnalyzer(homeDirectory: f.directory.appendingPathComponent(".sweep-test-home").path,
                                    processChecker: .init { _ in [:] }, volumeCollector: .init { _ in [:] }, pnpmVersion: { nil })
        for count in [1, 12] {
            let view = DiskProjection(try disk.report(root: root.path, topChildren: count, minPercent: 0))
            let args = ["agent", "disk", "--root", root.path, "--top-children", String(count), "--min-percent", "0"]
            try assertFields(["root", "summary", "byCategory"], from: f.run(args), match: view.report.document)
            let tree = view.report.document.root
            if count == 1 {
                let folded = try #require(tree.children?.first(where: { $0.isCollapsedOther == true }))
                let other = try #require(view[folded.id])
                #expect(other.path == nil && !other.mayBrowse && other.id != tree.id)
            } else {
                let item = try #require(view[row.resourceID])
                #expect(item.mayBrowse && item.path == row.source)
                let leaf = try #require(item.children.first)
                #expect(view.breadcrumbs(to: leaf.id).map(\.id) == [tree.id, item.id, leaf.id])
                #expect(view.breadcrumbs(to: "missing").isEmpty)
            }
        }
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("outside").path, withDestinationPath: "../absent")
        let partial = InventoryProjection(try ProjectSpaceInspector().inventory(root: root.path))
        #expect(partial.report.coverage == .partial && !partial.rows.isEmpty)
        try assertFields(fields, from: f.run(scan + ["--strict"]), match: partial.report.document, status: 1)
    }

    private struct NpmRunner: CommandRunning {
        let directory: URL
        func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
            let executableURL = directory.appendingPathComponent("npm")
            #expect(executable == executableURL.path)
            // Always execute our synthetic script, even on a host with a system-wide npm.
            return await ProcessRunner(config: .testing).run(
                executable: executableURL.path, arguments: arguments,
                environment: ["SWEEP_TEST_CALLS": directory.appendingPathComponent("calls").path])
        }
    }

    @Test func packageInstancesAndDirectedEdgesMatchAgent() async throws {
        let f = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        try f.installNpmPackages(["base": [:], "web": ["base": "5"]])
        let home = f.directory.appendingPathComponent(".sweep-test-home").path
        let discoverer = NodeEnvironmentDiscoverer(environment: ["PATH": f.directory.path, "HOME": home],
                                                   homeDir: home, searchPaths: [])
        let provider = NpmProvider(runner: NpmRunner(directory: f.directory), discoverer: discoverer)
        let scanner = PackageScanner(providers: [provider])
        let options = ScanOptions(includeMultipleEnvironments: false, workingDirectory: f.directory.path)
        let args = ["agent", "graph", "--provider", "npm", "--current-env-only"]
        for measure in [true, false] {
            let report = try await PackageGraphAnalyzer().report(providerIDs: ["npm"], options: options,
                                                                  includeSizes: measure, scanner: scanner)
            let view = PackageProjection(report)
            let graph = view.report.document
            try assertFields(["nodes", "edges", "clusters", "clusterLinks"], from: f.run(args + (measure ? [] : ["--no-size"])),
                             match: graph)
            let web = try #require(graph.nodes.first { $0.name == "web" })
            let base = try #require(graph.nodes.first { $0.name == "base" })
            #expect(view.neighborhood(of: web.id)?.dependencies.map(\.id) == [base.id])
            #expect(view.neighborhood(of: base.id)?.dependents.map(\.id) == [web.id])
            #expect(view.neighborhood(of: base.id)?.dependencies.isEmpty == true)
            #expect(view.neighborhood(of: "web") == nil)
            #expect((web.ownBytes != nil) == measure)
        }
    }

    @Test func duplicateNamesAndRuntimeLinksStaySeparateFromDependencies() async throws {
        let f = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let runtime = f.directory.appendingPathComponent("runtime")
        let npm = runtime.appendingPathComponent("bin/npm")
        try FileManager.default.createDirectory(at: npm.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: npm)
        let envs = try ["a", "b"].map { name in
            let executable = f.directory.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(at: executable, withDestinationURL: npm)
            return EnvironmentScanResult(id: name, label: name, kind: .custom, executablePath: executable.path, status: .ok)
        }
        let packages = envs.map { Package(name: "same", version: "1", providerID: "npm", environmentId: $0.id, instanceId: $0.id) }
        let source = Package(name: "node", version: "1", providerID: "homebrew_formula", installPath: runtime.path, instanceId: "node")
        // No brew executable or package metadata is supplied. Preserve the incomplete graph and its evidenced links.
        let scans = [
            PackageScanResult(providerID: "npm", displayName: "npm", status: .ok, packages: packages, environments: envs),
            PackageScanResult(providerID: "homebrew_formula", displayName: "brew", status: .ok, packages: [source]),
        ]
        let view = PackageProjection(try await PackageGraphAnalyzer().report(results: scans, includeSizes: false))
        #expect(view.report.coverage == .partial)
        #expect(view.neighborhood(of: "node")?.providedClusters.map(\.id) == ["env:npm:a", "env:npm:b"])
        for (id, other) in [("a", "b"), ("b", "a")] {
            let node = try #require(view.neighborhood(of: id))
            #expect(node.runtime?.id == "node")
            #expect(node.duplicates.map(\.id) == [other])
            #expect(node.dependencies.isEmpty && node.dependents.isEmpty)
        }
    }

    @Test func verifiedFootprintAndIndependentVolumeEvidenceMatchOffline() async throws {
        let f = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: f.directory) }
        let file = f.directory.appendingPathComponent("transient")
        let guardFile = f.directory.appendingPathComponent("keep")
        try Data(repeating: 1, count: 65_536).write(to: file)
        try Data("protected".utf8).write(to: guardFile)
        func checkpoint(_ name: String) throws -> String {
            let path = f.directory.appendingPathComponent(name).path
            let result = try f.run(["reclaim", "checkpoint", path, "--path", file.path, "--protect", guardFile.path, "--json", "--volume-counters-only"])
            #expect(result.status == 0, "\(result.stderr)")
            return path
        }
        let estimate = EstimateProjection(try ReclaimEstimator(volumeCollector: .localMetadata).report(paths: [file.path, file.path]))
        #expect(estimate.footprintBytes > 0 && estimate.estimatedBytes == nil)
        let target = try #require(estimate.targets.first)
        #expect(estimate.targets.count == 1 && estimate.footprintBytes == target.footprintBytes)
        try assertFields(["totalFootprintBytes", "targets", "spaceAccounting"],
                         from: f.run(["agent", "estimate", "--path", file.path, "--local-metadata"]), match: estimate.report.document)
        let before = try checkpoint("before.json")
        try FileManager.default.removeItem(at: file)
        for intact in [true, false] {
            if !intact { try Data("changed".utf8).write(to: guardFile) }
            let after = try checkpoint(intact ? "after.json" : "altered.json")
            let view = VerificationProjection(try await ReclaimVerifier().compare(before: before, after: after))
            #expect(view.targetDeltas.map(\.id) == [target.id])
            #expect(view.integrity.passed == intact)
            #expect(view.report.gaps.isEmpty == view.report.document.isComplete)
            #expect(view.footprintReducedBytes > 0 && !view.report.executionAllowed)
            try assertFields(["footprintReducedBytes", "targetDeltas", "volumeDeltas", "integrity", "baselineSpaceAccounting"],
                             from: f.run(["agent", "verify", before, after]), match: view.report.document, status: intact ? 0 : 1)
        }
    }

    @Test func cancelledAndSupersededReadsCannotOverwriteAnotherWindowRequest() async throws {
        let session = ObservationSession<Int>()
        for superseded in [true, false] {
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (release, finish) = AsyncStream<Void>.makeStream()
            let slow = Task {
                try await session.load {
                    signal.finish()
                    // Simulate a platform observation returning a result despite cancellation.
                    await Task.detached { for await _ in release {} }.value
                    return 1
                }
            }
            for await _ in started {}
            if superseded {
                let newValue = try await session.load { 2 }
                #expect(newValue == 2)
            } else {
                await session.cancel()
            }
            finish.finish()
            await #expect(throws: CancellationError.self) { try await slow.value }
            switch await session.state {
            case .ready(2): #expect(superseded)
            case .cancelled: #expect(!superseded)
            default: Issue.record("A late result overwrote the request state")
            }
        }
    }
}
