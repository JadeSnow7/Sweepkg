import Foundation
import Testing
@testable import SweepPkgCore

struct LocalInventoryTests {
    private func fixture() throws -> URL {
        let temporary = try #require(canonicalPath(FileManager.default.temporaryDirectory.path))
        let prefix = URL(fileURLWithPath: temporary, isDirectory: true)
            .appendingPathComponent("SweepPkg-local-\(UUID().uuidString)")
        for path in ["Cellar/lib/1", "Cellar/demo/2", "Caskroom/utility/3", "lib/node_modules/@scope/tiny", "bin"] {
            try FileManager.default.createDirectory(at: prefix.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for (path, body) in [
            ("Cellar/lib/1/INSTALL_RECEIPT.json", #"{"installed_on_request":false,"runtime_dependencies":[]}"#),
            ("Cellar/demo/2/INSTALL_RECEIPT.json", #"{"installed_on_request":true,"runtime_dependencies":[{"full_name":"tap/lib","declared_directly":true},{"full_name":"ignored","declared_directly":false}]}"#),
            ("lib/node_modules/@scope/tiny/package.json", #"{"name":"@scope/tiny","version":"1.2","dependencies":{"unseen":"1"}}"#),
            ("bin/brew", "#!/bin/sh\nexit 97\n"), ("bin/npm", "#!/bin/sh\nexit 98\n"),
        ] {
            let url = prefix.appendingPathComponent(path)
            try Data(body.utf8).write(to: url)
            if path.hasPrefix("bin/") { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        }
        return prefix
    }

    @Test func standardReceiptsPopulateOneStableObservation() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalPackageInventory(prefixes: [root])
        let scans = try local.read(providerIDs: ["npm", "homebrew_cask", "homebrew_formula", "npm"])
        #expect(scans.map(\.providerID) == LocalPackageInventory.providers)
        #expect(scans.allSatisfy { $0.status == .ok }, "\(scans.map(\.status))")
        let observation = try await PackageGraphAnalyzer().observe(results: scans, includeSizes: false)
        let nodes = observation.report.document.nodes
        #expect(nodes.count == 4)
        #expect(nodes.allSatisfy { $0.ownBytes == nil })
        let demo = try #require(nodes.first { $0.name == "demo" })
        #expect(observation.graph.directDependencies(of: demo.id).map(\.name) == ["lib"])
        let tiny = try #require(nodes.first { $0.provider == "npm" })
        #expect(tiny.name == "@scope/tiny")
        #expect(observation.graph.unresolvedDependencies(of: tiny.id) == ["unseen"])
        #expect(observation.report.gaps.contains { $0.code == "unresolved_dependency" && $0.subject == tiny.id })
        #expect(observation.report.coverage == .partial)
        #expect(observation.snapshot.generatedAt == observation.report.document.generatedAt)
        #expect(observation.snapshot.providers.flatMap(\.packages).count == nodes.count)
        let again = try await PackageGraphAnalyzer().observe(results: try local.read(providerIDs: LocalPackageInventory.providers),
                                                             includeSizes: true)
        #expect(again.report.document.nodes.map(\.id) == nodes.map(\.id))
        #expect(again.report.document.nodes.contains { ($0.ownBytes ?? 0) > 0 })
        #expect(again.snapshot.providers.first?.packages.first?.dependencies == ["lib"])
        #expect(again.report.executionAllowed == false)
        #expect(observation.measuredBytes() == nil)
        #expect((again.measuredBytes() ?? 0) > 0)
        #expect(again.sizes?.warnings.contains { $0.contains("unresolved dependency") } == true)
    }

    @Test func unreadableRecordsAndLinksNeverBecomeEmptySuccess() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let local = LocalPackageInventory(prefixes: [root])
        let missing = try LocalPackageInventory(prefixes: [root.appendingPathComponent("gone")]).read(providerIDs: ["npm"])
        #expect(missing.first?.status == .notInstalled)
        #expect(throws: PackageGraphRequestError.self) { try local.read(providerIDs: ["pip"]) }
        #expect(throws: PackageGraphRequestError.self) { try local.read(providerIDs: []) }
        let receipt = root.appendingPathComponent("Cellar/demo/2/INSTALL_RECEIPT.json")
        try fm.removeItem(at: receipt)
        try fm.createSymbolicLink(at: receipt, withDestinationURL: root.appendingPathComponent("Cellar/lib/1/INSTALL_RECEIPT.json"))
        let modules = root.appendingPathComponent("lib/node_modules")
        try fm.createSymbolicLink(at: modules.appendingPathComponent("outside"), withDestinationURL: root)
        let result = try local.read(providerIDs: ["homebrew_formula", "npm"])
        #expect(result.first?.packages.count == 2)
        #expect(result[1].packages.count == 1)
        #expect(result.allSatisfy { $0.hasIncompleteScan })
        let observation = try await PackageGraphAnalyzer().observe(results: result, includeSizes: false)
        #expect(observation.report.coverage == .partial)
        #expect(observation.snapshot.providers.first?.packages.first?.dependencies == nil)
        #expect(observation.report.document.edges.isEmpty)
        let deps = DepsDocument(graph: observation.graph, query: "lib")
        #expect(deps.matches?.first?.isSafeToRemove == false && !deps.warnings.isEmpty)
        #expect(observation.report.gaps.contains { $0.code == "dependency_metadata_unavailable" })
        try fm.removeItem(at: modules)
        try fm.createDirectory(at: modules, withIntermediateDirectories: false)
        let empty = try await PackageGraphAnalyzer().observe(results: try local.read(providerIDs: ["npm"]))
        #expect(empty.report.coverage == .complete && empty.report.document.nodes.isEmpty)
        try Data("not a directory".utf8).write(to: modules.appendingPathComponent("invalid"))
        let invalid = try await PackageGraphAnalyzer().observe(results: try local.read(providerIDs: ["npm"]))
        #expect(invalid.report.coverage != .complete)
    }

    @Test func missingEmptyAndFailedSourcesAreDistinctInEveryLocalReadout() async throws {
        let prefix = try fixture()
        defer { try? FileManager.default.removeItem(at: prefix) }
        let local = LocalPackageInventory(prefixes: [prefix])
        let root = prefix.appendingPathComponent("lib/node_modules")
        try FileManager.default.removeItem(at: root)
        for status in ["provider_unavailable", "empty", "provider_failed"] {
            if status == "empty" { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
            if status == "provider_failed" { try Data().write(to: root.appendingPathComponent("invalid")) }
            let scans = try local.read(providerIDs: ["npm"])
            let value = try await PackageGraphAnalyzer().observe(results: scans)
            let sizes = try #require(value.sizes)
            let isEmpty = status == "empty"
            let warnings = [
                value.report.document.warnings,
                DepsDocument(graph: value.graph).warnings,
                DepsDocument(observation: value, query: "tiny").warnings,
                SizeDocument(report: sizes, query: nil, sort: .own, top: nil).warnings,
                DoctorDocument(results: scans).warnings ?? [],
                DuplicatesDocument(results: scans, graph: value.graph, sizes: sizes).warnings ?? []
            ]
            for messages in warnings {
                if isEmpty { #expect(messages.isEmpty) }
                else { #expect(messages.contains { $0.contains("[\(status)] npm:") }) }
            }
            #expect(value.report.coverage == (isEmpty ? .complete : .unavailable))
            #expect(!value.report.gaps.contains { $0.code == "graph_warning" })
            #expect(value.measuredBytes() == (isEmpty ? 0 : nil))
            #expect(value.measuredBytes(for: "npm") == (isEmpty ? 0 : nil))
            #expect(value.measuredBytes(for: "unselected") == nil)
        }
        // A v0.4 provider result has no opt-in inventory evidence. It keeps its old keys and warnings.
        let legacy = [PackageScanResult.notInstalled(providerID: "npm", displayName: "npm")]
        let old = try await PackageGraphAnalyzer().observe(results: legacy)
        #expect(old.report.document.warnings.isEmpty && old.sizes?.warnings.isEmpty == true)
        let doc = try SweepPkgJSON.encode(DoctorDocument(results: legacy))
        let json = try #require(JSONSerialization.jsonObject(with: doc) as? [String: Any])
        #expect(json["warnings"] == nil)
    }

    @Test func oversizedDirectoriesStillConsumeTheSharedEntryBudget() throws {
        let fm = FileManager.default
        let first = try fixture()
        let second = try fixture()
        defer {
            try? fm.removeItem(at: first)
            try? fm.removeItem(at: second)
        }
        let modules = first.appendingPathComponent("lib/node_modules")
        for path in ["0-good", "@a/one", "@a/two", "@a/three"] {
            try fm.createDirectory(at: modules.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data(#"{"version":"1"}"#.utf8).write(to: modules.appendingPathComponent("0-good/package.json"))
        // Three entries at the root leave two for @a. The overflow must not
        // let @scope/tiny or another installation prefix reuse this budget.
        var local = LocalPackageInventory(prefixes: [first, second])
        local.entryLimit = 5
        let partial = try #require(local.read(providerIDs: ["npm"]).first)
        #expect(partial.status == .ok && partial.hasIncompleteScan)
        #expect(partial.packages.map(\.name) == ["0-good"])
        #expect(partial.environments.count == 2)
        #expect(partial.environments.allSatisfy { !$0.isComplete })

        // A failed top-level directory must also use up its share.
        local.entryLimit = 2
        let failed = try #require(local.read(providerIDs: ["npm"]).first)
        #expect(failed.status != .ok && failed.packages.isEmpty)
        var exact = LocalPackageInventory(prefixes: [second])
        exact.entryLimit = 2
        let complete = try #require(exact.read(providerIDs: ["npm"]).first)
        #expect(complete.isComplete && complete.packages.map(\.name) == ["@scope/tiny"])
    }

    @Test func independentPrefixesNeverCollideOrHidePartialSources() async throws {
        let first = try fixture()
        let second = try fixture()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let providers = LocalPackageInventory.providers
        let both = try LocalPackageInventory(prefixes: [first, second, first]).read(providerIDs: providers)
        #expect(both.allSatisfy { $0.environments.count == 2 && $0.isComplete })
        let observation = try await PackageGraphAnalyzer().observe(results: both, includeSizes: false)
        #expect(observation.report.document.nodes.count == 8)
        let duplicates = DuplicatesDocument(results: both, graph: observation.graph, sizes: nil)
        #expect(!duplicates.groups.isEmpty && duplicates.groups.allSatisfy { $0.recommendation == nil })
        #expect(duplicates.groups.flatMap(\.instances).allSatisfy { $0.pathHit == nil })
        #expect(observation.graph.nodes.filter { $0.name == "demo" }.allSatisfy { demo in
            let targets = observation.graph.directDependencies(of: demo.id)
            return targets.count == 1 && targets.first?.environmentId == demo.environmentId
        })
        let reverse = try LocalPackageInventory(prefixes: [second, first]).read(providerIDs: providers)
        #expect(both.flatMap(\.packages).map(\.analysisKey) == reverse.flatMap(\.packages).map(\.analysisKey))
        let only = try LocalPackageInventory(prefixes: [second]).read(providerIDs: providers)
        #expect(Set(only.flatMap(\.packages).map(\.analysisKey)).isSubset(of: Set(both.flatMap(\.packages).map(\.analysisKey))))
        let before = try SweepPkgJSON.encode(observation.snapshot)
        _ = try JSONDecoder().decode(SnapshotDocument.self, from: before)
        let directory = first.appendingPathComponent("Cellar")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: second.appendingPathComponent("Cellar"))
        let partial = try LocalPackageInventory(prefixes: [first, second]).read(providerIDs: ["homebrew_formula"])
        #expect(partial.first?.status == .ok && partial.first?.hasIncompleteScan == true)
        #expect(partial.first?.packages.count == 2)
        let after = try await PackageGraphAnalyzer().observe(results: partial, includeSizes: false)
        let diff = SnapshotDiffer.compare(before: observation.snapshot, after: after.snapshot, beforeFile: "a", afterFile: "b")
        #expect(diff.summary.removed == 0 && diff.summary.incomparable > 0)
    }

    @Test func ambiguousOrMismatchedDeclarationsNeverInventEdges() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let local = LocalPackageInventory(prefixes: [root])
        let single = try await read()
        let lib = root.appendingPathComponent("Cellar/lib/2")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: false)
        try Data(#"{"runtime_dependencies":[]}"#.utf8).write(to: lib.appendingPathComponent("INSTALL_RECEIPT.json"))
        let npm = root.appendingPathComponent("lib/node_modules/unseen")
        try FileManager.default.createDirectory(at: npm, withIntermediateDirectories: false)
        try Data(#"{"version":"2.0.0"}"#.utf8).write(to: npm.appendingPathComponent("package.json"))
        func read() async throws -> PackageObservation {
            try await PackageGraphAnalyzer().observe(results: try local.read(providerIDs: ["homebrew_formula", "npm"]), includeSizes: false)
        }
        let ambiguous = try await read()
        #expect(ambiguous.graph.edgeCount == 0)
        let comparison = PackageComparison(before: single.snapshot, after: ambiguous.snapshot, beforeFile: "one", afterFile: "two")
        let uncertain = try #require(comparison.graph?.edges.first)
        #expect(uncertain.diffState == .removed)
        #expect(comparison.confirmedState(of: uncertain) == nil)
        let demo = try #require(ambiguous.graph.nodes.first { $0.name == "demo" })
        #expect(ambiguous.graph.unresolvedDependencies(of: demo.id) == ["lib"])
        let review = DepsDocument(observation: ambiguous, query: "lib")
        let identities = Set(review.matches?.map(\.instanceId) ?? [])
        #expect(identities.count == 2)
        for entry in review.matches ?? [] {
            let impact = try #require(entry.removalPreview)
            #expect(!entry.isSafeToRemove && impact.limitedEvidence && !impact.executionAllowed)
            #expect(impact.instanceID == entry.instanceId)
            #expect(Set(impact.sameEnvironmentPeers) == identities.subtracting([entry.instanceId]))
            #expect(impact.dependentInstanceIDs.isEmpty && impact.runtimeClusterIDs.isEmpty)
        }
        let receipt = root.appendingPathComponent("Cellar/demo/2/INSTALL_RECEIPT.json")
        try Data(#"{"runtime_dependencies":[{"full_name":"lib","declared_directly":true,"pkg_version":"2"}]}"#.utf8).write(to: receipt)
        let matched = try await read()
        #expect(matched.graph.directDependencies(of: demo.id).map(\.version) == ["2"])
        #expect(matched.graph.edgeCount == 1)
        let target = try #require(matched.graph.directDependencies(of: demo.id).first)
        #expect(matched.removalPreview(of: target.id)?.dependentInstanceIDs == [demo.id])
        let legacy = DepsDocument(graph: matched.graph, query: "lib")
        let output = try SweepPkgJSON.encode(legacy)
        #expect(!String(decoding: output, as: UTF8.self).contains("removalPreview"))
        // Snapshot v2 stores names only. A saved graph must not re-expand an ambiguous pair.
        let graph = GraphDocument(before: ambiguous.snapshot, after: matched.snapshot, beforeFile: "a", afterFile: "b")
        #expect(graph.edges.isEmpty)
    }
}
