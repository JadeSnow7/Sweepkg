import Darwin
import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

/// Build the independent release product first. No lookup through PATH or Homebrew.
private let agentExecutable = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: ".build/release/sweep-pkg")

private extension SampleFiles {
    func agent(_ arguments: [String]) async throws -> [String: Any] {
        let run = await ProcessRunner(config: .production).run(
            executable: agentExecutable.path, arguments: ["agent"] + arguments,
            environment: ["HOME": base.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"])
        #expect(run.exitCode == 0 && !run.stdoutTruncated && !run.stderrTruncated,
                "\(String(decoding: run.stderr, as: UTF8.self))")
        let json = try JSONSerialization.jsonObject(with: run.stdout)
        let envelope = try #require(json as? [String: Any])
        if envelope["coverage"] as? String == "partial" {
            let error = try JSONSerialization.jsonObject(with: run.stderr)
            let diagnostic = try #require(error as? [String: Any])
            #expect(diagnostic["kind"] as? String == "agent_diagnostic")
            #expect(diagnostic["code"] as? String == "partial" && diagnostic["exitCode"] as? Int == 0)
            #expect((envelope["gaps"] as? [[String: Any]])?.isEmpty == false)
        } else { #expect(run.stderr.isEmpty) }
        #expect(envelope["executionAllowed"] as? Bool == false)
        #expect(envelope["schemaVersion"] as? Int == SweepPkgSchema.currentVersion)
        return try #require(envelope["document"] as? [String: Any])
    }
}

private func equal(_ fields: [String], _ cli: [String: Any], _ value: some Encodable) throws {
    let encoded = try SweepPkgJSON.encode(value)
    let object = try JSONSerialization.jsonObject(with: encoded)
    let document = try #require(object as? [String: Any])
    for name in fields {
        let actual = try #require(cli[name] as? NSObject)
        let expected = try #require(document[name] as? NSObject)
        #expect(actual.isEqual(expected), "Mismatch in \(name)")
    }
}

extension WorkspaceTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: agentExecutable.path),
                   "Build the root release sweep-pkg product to compare the native example."))
    func releaseAgentReadsTheSameNativeFixture() async throws {
        let workspace = try await WorkspaceData.read(nil)
        let files = try #require(workspace.source.example)
        let space = try #require(workspace.space)
        let path = files.project.path

        let inventory = try await files.agent(["scan", "--root", path])
        try equal(["resources", "summary", "coverage", "spaceAccounting", "sharedFiles"], inventory,
                  space.inventory.report.document)
        let disk = try await files.agent(["disk", "--root", path, "--max-depth", "5", "--top-children", "24", "--min-percent", "0.5"])
        try equal(["summary", "root", "byCategory"], disk, space.disk.report.document)

        // The sample intentionally uses an unmeasured, fictional volume. The CLI observes the
        // real temporary volume, whose snapshots may change the estimate or number of choices.
        // Compare the shared resource decisions independently of those two observations.
        let preview = try workspace.source.preview()
        let candidate = try #require(preview.choices.first?.proposed.first,
            "\(preview.report.gaps.map(\.code)) \(preview.choices.map { $0.excluded.map(\.reasonCodes) })")
        let cliPlan = try await files.agent(["plan", "--root", path, "--volume", path, "--goal-bytes", "2000000",
                                       "--protect", files.protectedSource.path, "--pid", String(getpid())])
        let sameVolume = PlanProjection(try ReclaimPlanner().preview(
            roots: [path], volume: path, goalBytes: 2_000_000, protect: [files.protectedSource.path], pids: [getpid()]))
        try equal(["scope", "plans", "coverage", "blockerCodes", "summary"], cliPlan, sameVolume.report.document)
        let plans = try #require(cliPlan["plans"] as? [[String: Any]])
        let first = try #require(plans.first)
        let proposed = try #require(first["selected"] as? [[String: Any]])
        let excluded = try #require(first["excluded"] as? [[String: Any]])
        try equal(["resourceID", "grade", "action", "path", "rebuildCost"], #require(proposed.first), candidate)
        let root = try #require(excluded.first { $0["resourceID"] as? String == space.root.id })
        #expect(root["grade"] as? String == "protected" && cliPlan["executionAllowed"] as? Bool == false)
        try files.checkPayload()
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: agentExecutable.path),
                   "Build the root release sweep-pkg product for the graph comparison."))
    func releaseGraphMatchesBothIsolatedNpmEnvironments() async throws {
        let workspace = try await WorkspaceData.read(nil)
        let files = try #require(workspace.source.example)
        let example = try #require(workspace.packages)
        let environments = ["web", "studio"]
        var tools: [URL] = []
        defer {
            for tool in tools {
                _ = unlink(tool.path)
                _ = rmdir(tool.deletingLastPathComponent().path)
            }
        }
        // Expose only the generated installation metadata to both public interfaces.
        // Never look up npm from the host. The fixture command rejects other requests.
        for id in environments {
            let env = files.base.appending(path: id)
            let nodes = example.report.document.nodes.filter { $0.provider == "npm" && $0.environmentId == id }
            let packages = Dictionary(uniqueKeysWithValues: nodes.map { ($0.name, ["version": $0.version]) })
            let data = try JSONSerialization.data(withJSONObject: ["dependencies": packages], options: .sortedKeys)
            let list = String(decoding: data, as: UTF8.self)
            try #require(!list.contains("'"))
            let command = """
            #!/bin/sh
            case "$*" in
              'ls -g --depth=0 --json') printf '%s\\n' '\(list)' ;;
              'root -g') cd "$(dirname "$0")/.." && pwd -P ;;
              *) exit 97 ;;
            esac
            """
            let bin = env.appending(path: "bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
            let tool = bin.appending(path: "npm")
            try Data(command.utf8).write(to: tool, options: .withoutOverwriting)
            tools.append(tool)
            try #require(chmod(tool.path, 0o700) == 0)
        }
        let paths = tools.map { $0.path }
        let options = ScanOptions(extraEnvironmentPaths: paths, onlyExplicitEnvironments: true)
        let report = try await PackageGraphAnalyzer().report(providerIDs: ["npm"], options: options)
        let view = PackageProjection(report)
        let graph = view.report.document
        let cli = try await files.agent(["graph", "--provider", "npm", "--only-env-path"]
                                        + paths.flatMap { ["--env-path", $0] })
        try equal(["nodes", "edges", "clusters", "clusterLinks", "summary"], cli, graph)
        #expect(graph.nodes.count == 14 && graph.clusters.count == 2 && graph.summary.duplicateGroupCount == 3)
        let layout = GalaxyLayout(graph: graph, matches: graph.nodes, selection: nil, size: .init(width: 640, height: 415))
        #expect(Set(layout.stars.map(\.id)) == Set(graph.nodes.map(\.id)))
        #expect(Set(layout.links.map(\.id)) == Set(graph.edges.map(\.id)))
        for node in graph.nodes {
            let sample = try #require(example.report.document.nodes.first { $0.installPath == node.installPath })
            let reference = try #require(example.neighborhood(of: sample.id))
            let current = try #require(view.neighborhood(of: node.id))
            #expect(node.ownBytes != nil && node.ownBytes == sample.ownBytes)
            #expect(node.closureBytes == sample.closureBytes)
            #expect(Set(current.dependencies.map(\.installPath)) == Set(reference.dependencies.map(\.installPath)))
            #expect(Set(current.duplicates.map(\.installPath)) == Set(reference.duplicates.map(\.installPath)))
            #expect(current.runtime == nil && reference.runtime?.name == "node")
        }
    }
}
