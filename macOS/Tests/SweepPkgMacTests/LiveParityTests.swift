import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

/// Opt in explicitly. This is the same directory as the native window check.
/// Never write raw package lists, snapshots, paths or diagnostics to disk/logs.
@MainActor
struct LiveParityTests {
    private struct Mismatch: Error, CustomStringConvertible {
        let description: String
        init(_ field: String) { description = "Parity check failed for " + field }
    }

    private let mac = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private let packages = ["--local-metadata", "--provider", "homebrew_formula", "--provider", "homebrew_cask", "--provider", "npm"]

    private func run(_ args: [String]) async throws -> Data {
        let executable = mac.deletingLastPathComponent().appending(path: ".build/release/sweep-pkg")
        let run = await ProcessRunner(config: .production).run(executable: executable.path, arguments: args,
            environment: ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"])
        guard !run.stdoutTruncated, !run.stderrTruncated, run.exitCode == 0 || run.exitCode == 1,
              let body = try? JSONSerialization.jsonObject(with: run.stdout) as? [String: Any],
              body["schemaVersion"] as? Int == 2 else { throw Mismatch("executable output") }
        if args.first == "agent" {
            guard body["executionAllowed"] as? Bool == false, let coverage = body["coverage"] as? String else {
                throw Mismatch("read-only envelope")
            }
            let expectedCode: Int32 = coverage == "unavailable" || (coverage == "partial" && args.contains("--strict")) ? 1 : 0
            guard run.exitCode == expectedCode else { throw Mismatch("exit code") }
            if coverage == "complete" {
                guard run.stderr.isEmpty else { throw Mismatch("diagnostic stream") }
            } else {
                guard let diagnostic = try? JSONSerialization.jsonObject(with: run.stderr) as? [String: Any],
                      diagnostic["code"] as? String == coverage, diagnostic["kind"] as? String == "agent_diagnostic"
                else { throw Mismatch("partial diagnostic") }
            }
        } else if run.exitCode != 0 { throw Mismatch("read command") }
        return run.stdout
    }

    /// Timestamps and mutable free-space counters advance independently between
    /// processes. Keep all logical, allocated, estimated and per-resource fields.
    private func stable(_ data: Data) throws -> NSDictionary {
        func clean(_ item: Any) -> Any {
            if let list = item as? [Any] { return list.map(clean) }
            guard let map = item as? [String: Any] else { return item }
            let transient: Set<String> = ["generatedAt", "observedAt", "scanDurationMs", "availableBytes", "usedBytes"]
            return map.filter { !transient.contains($0.key) }.mapValues(clean)
        }
        guard let object = clean(try JSONSerialization.jsonObject(with: data)) as? NSDictionary else { throw Mismatch("JSON shape") }
        return object
    }

    private func compare(_ label: String, _ cli: Data, _ observed: some Encodable) throws {
        let a = try stable(cli)
        let b = try stable(SweepPkgJSON.encode(observed))
        if !a.isEqual(b) {
            // Field names only. Do not hand Testing either operand on a mismatch.
            let left = (a["document"] as? NSDictionary) ?? a
            let right = (b["document"] as? NSDictionary) ?? b
            let keys = Set((left.allKeys + right.allKeys).compactMap { $0 as? String })
            let changed = keys.filter { !(left[$0] as? NSObject ?? NSNull()).isEqual(right[$0]) }
            throw Mismatch(label + " " + changed.sorted().joined(separator: ","))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SWEEPPKG_LOCAL_PARITY"] == "1",
                   "Opt in only on the approved Mac with a local release CLI."))
    func releaseAndLiveWindowShareTheSameObservation() async throws {
        let scope = LocalScope()
        let approved = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "workspace/Sweepkg/macOS", directoryHint: .isDirectory)
        guard mac.standardizedFileURL == approved.standardizedFileURL
        else { throw Mismatch("explicit project") }
        try scope.check(mac)
        let graph = ["agent", "graph", "--no-size"] + packages
        let disk = ["agent", "disk", "--local-metadata", "--root", mac.path, "--max-depth", "5",
                    "--top-children", "24", "--min-percent", "0.5"]
        let inventory = ["agent", "scan", "--root", mac.path]
        let plan = ["agent", "plan", "--local-metadata", "--root", mac.path, "--volume", mac.path, "--goal-bytes", "2000000"]
        let start = Date()
        let graphA = try await run(graph)
        let diskA = try await run(disk)
        let inventoryA = try await run(inventory)
        let planA = try await run(plan)
        let model = WorkspaceModel()
        model.start(arguments: ["SweepPkg", "--folder", mac.path])
        await model.waitForRequest()
        guard let space = model.space, let projection = model.graph, let observation = projection.observation,
              let doctor = projection.doctor, let sources = space.root.children?.first(where: { $0.name == "Sources" }),
              !model.isExample, model.data?.source.options.metadataOnly == true else { throw Mismatch("startup") }
        model.preview()
        await model.waitForRequest()
        guard case .preview(let preview) = model.review else { throw Mismatch("preview") }
        model.closeReview()
        let measure = ["agent", "estimate", "--local-metadata", "--path", sources.path]
        let estimateA = try await run(measure)
        model.toggleEstimate(sources.id)
        model.estimate()
        await model.waitForRequest()
        guard let estimate = model.estimateResult else { throw Mismatch("joint estimate") }
        model.panel = nil
        try compare("estimate A", estimateA, estimate.report)
        try compare("estimate B", try await run(measure), estimate.report)
        try compare("graph A", graphA, projection.report)
        try compare("graph B", try await run(graph + ["--strict"]), projection.report)
        try compare("disk A", diskA, space.disk.report)
        try compare("disk B", try await run(disk), space.disk.report)
        try compare("inventory A", inventoryA, space.inventory.report)
        try compare("inventory B", try await run(inventory), space.inventory.report)
        try compare("plan A", planA, preview.report)
        try compare("plan B", try await run(plan + ["--strict"]), preview.report)
        let bracket = Date().timeIntervalSince(start)
        let records = observation.results.map(ProviderScanRecord.init)
        try compare("list", try await run(["list", "--json"] + packages), ListDocument(providers: records))
        try compare("search", try await run(["search", "sweep-pkg", "--json"] + packages),
                    SearchDocument(query: "sweep-pkg", providers: records))
        try compare("duplicates", try await run(["duplicates", "--json", "--no-size"] + packages),
                    DuplicatesDocument(results: observation.results, graph: observation.graph, sizes: nil, warnings: observation.metadata.warnings))
        try compare("doctor", try await run(["doctor", "--json"] + packages), doctor)
        try compare("graph", try await run(["graph", "--json", "--no-size"] + packages), projection.report.document)
        try compare("deps", try await run(["deps", "sweep-pkg", "--json"] + packages),
                    DepsDocument(observation: observation, query: "sweep-pkg"))
        try compare("leaves", try await run(["deps", "--leaves", "--json"] + packages),
                    DepsDocument(observation: observation, query: nil))
        if let runtime = observation.report.document.clusterLinks.first?.sourceNodeId,
           let selected = observation.graph.node(id: runtime), selected.providerID == "homebrew_formula",
           selected.name.split(separator: "@").first == "node" {
            let anticipated = DepsDocument(observation: observation, query: selected.name)
            guard let impact = anticipated.matches?.first(where: { $0.instanceId == runtime })?.removalPreview,
                  !impact.runtimeClusterIDs.isEmpty, !impact.executionAllowed else { throw Mismatch("runtime preview") }
            try compare("runtime", try await run(["deps", selected.name, "--json"] + packages), anticipated)
            print("LIVE matched additional runtime impact preview, execution disabled")
        }
        try compare("disk", try await run(["disk", mac.path, "--json", "--local-metadata", "--max-depth", "5",
                                           "--top-children", "24", "--min-percent", "0.5"]), space.disk.report.document)
        try compare("project size", try await run(["project", "size", mac.path, "--root", mac.path, "--json"]),
                    space.inventory.report.document)
        try compare("reclaim estimate", try await run(["reclaim", "estimate", "--json", "--local-metadata",
                                                        "--path", sources.path]), estimate.report.document)
        try compare("reclaim plan", try await run(["reclaim", "plan", "--json"] + plan.dropFirst(2)), preview.report.document)
        let stats = projection.report.document.summary
        let diskStats = space.disk.report.document.summary
        func summary(_ gaps: [ResourceReportGap]) -> String {
            Dictionary(grouping: gaps, by: \.code).map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ",")
        }
        let counts = LocalPackageInventory.providers.map { provider in
            let count = observation.results.first { $0.providerID == provider }?.packages.count ?? 0
            return "\(provider)=\(count)"
        }
        print("LIVE sources \(counts.joined(separator: ",")); graph \(projection.report.coverage.rawValue) \(summary(projection.report.gaps))")
        print("LIVE disk \(space.disk.report.coverage.rawValue) safe \(diskStats.reclaimableBytes), caution \(diskStats.cautionBytes), project \(space.inventory.report.coverage.rawValue) \(summary(space.inventory.report.gaps))")
        print("LIVE estimate \(estimate.report.coverage.rawValue) \(summary(estimate.report.gaps)), plan \(summary(preview.report.gaps))")
        print("LIVE matched 5 bracketed agent reports + 11 read commands in memory; interval-ms \(Int(bracket * 1000))")
        print("LIVE packages \(stats.nodeCount), dependencies \(stats.edgeCount), clusters \(stats.clusterCount), runtimes \(stats.clusterLinkCount), gaps \(projection.report.gaps.count)")
        print("LIVE files \(diskStats.fileCount), physical \(diskStats.totalPhysicalBytes), groups \(space.inventory.rows.count), projects \(space.inventory.report.document.summary.projectCount)")
        print("LIVE estimated scope footprint \(estimate.footprintBytes), has immediate estimate \(estimate.estimatedBytes != nil), preview \(preview.report.coverage.rawValue), execution \(preview.report.executionAllowed)")
    }
}
