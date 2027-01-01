import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

@MainActor
extension WorkspaceTests {
    @Test func localReceiptSizesAreOptInAndResetWhenStopped() async throws {
        let files = try SampleFiles()
        let prefix = files.base.appending(path: "fixture-prefix")
        defer { try? FileManager.default.removeItem(at: prefix) }
        for (name, receipt, count) in [
            ("library", #"{"version":"1.0.0"}"#, 131_072),
            ("client", #"{"version":"2.0.0","dependencies":{"library":"1.0.0"}}"#, 8_192)
        ] {
            let root = prefix.appending(path: "lib/node_modules/" + name)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(receipt.utf8).write(to: root.appending(path: "package.json"))
            try Data(repeating: 12, count: count).write(to: root.appending(path: "payload"))
        }
        let model = WorkspaceModel(scope: .init(workspace: files.base, inventory: .init(prefixes: [prefix])))
        model.start(arguments: ["SweepPkg"])
        await model.waitForRequest()
        #expect(model.filtered.count == 2 && model.filtered.allSatisfy { $0.ownBytes == nil })
        let selected = try #require(model.packageID)
        model.panel = .providers
        model.choose(providers: ["npm"], includeSizes: true)
        await model.waitForRequest()
        let observation = try #require(model.graph?.observation)
        let reference = await DiskUsageAnalyzer.analyze(results: observation.results, graph: observation.graph,
                                                         warnings: observation.metadata.warnings)
        #expect(model.filtered.allSatisfy { ($0.ownBytes ?? 0) > 0 })
        for metric in SizeSortMetric.allCases {
            model.packageFilter.sizeOrder = metric
            model.packageFilter.sizeLimit = 1
            let top = SizeDocument(report: reference, sort: metric, top: 1)
            #expect(model.filtered.map(\.id) == top.packages.map(\.analysisKey))
            #expect(model.packageID == selected)
        }
        model.panel = .providers
        model.choose(providers: ["npm"])
        await model.waitForRequest()
        #expect(model.packageFilter.sizeOrder == nil && model.packageFilter.sizeLimit == nil)
        #expect(model.filtered.count == 2 && model.filtered.allSatisfy { $0.ownBytes == nil })
        try files.checkPayload()
    }

    @Test func measuredRankingsMatchSizeDocumentForEachMetricAndLimit() async throws {
        let model = WorkspaceModel()
        model.load()
        await model.waitForRequest()
        let sizes = try #require(model.graph?.observation?.sizes)
        let selected = model.packageID
        for metric in SizeSortMetric.allCases {
            model.packageFilter.sizeOrder = metric
            model.packageFilter.sizeLimit = 3
            let size = SizeDocument(report: sizes, sort: metric, top: 3)
            #expect(model.filtered.map(\.id) == size.packages.map(\.analysisKey))
            #expect(model.packageID == selected)
            model.packageFilter.sizeLimit = nil
            let complete = SizeDocument(report: sizes, sort: metric)
            #expect(model.filtered.map(\.id) == complete.packages.map(\.analysisKey))
            #expect(model.filtered.last?.ownBytes == nil)
        }
        model.packageFilter.searchMode = .exactName
        model.packageFilter.sizeOrder = .closure
        model.packageFilter.sizeLimit = 1
        model.query = "ViT"
        #expect(model.filtered.isEmpty)
        model.query = "ViTe"
        let ranked = SizeDocument(report: sizes, query: model.query, sort: .closure, top: 1)
        #expect(model.filtered.map(\.id) == ranked.packages.map(\.analysisKey))
        #expect(PackageNameQuery("Some_Package").matches("some.package", provider: "pip"))
        #expect(!PackageNameQuery("Some_Package").matches("some.package", provider: "npm"))
        model.query = ""
        model.packageFilter.sizeOrder = nil
        #expect(model.packageFilter.sizeLimit == nil)
        #expect(model.filtered.count == sizes.packages.count)
    }

    @Test func filtersAndImpactUseTheSameInstancesAsCLIReports() async throws {
        let model = WorkspaceModel()
        model.load()
        await model.waitForRequest()
        let projection = try #require(model.graph)
        let observation = try #require(projection.observation)
        let initialID = try #require(model.packageID)
        let provider = try #require(observation.report.document.clusterLinks.first?.sourceNodeId)
        let review = try #require(observation.removalPreview(of: provider))
        let details = try #require(projection.neighborhood(of: provider))
        #expect(Set(review.runtimeClusterIDs) == Set(details.providedClusters.map(\.id)))
        #expect(review.dependentInstanceIDs == projection.affected(by: provider).map(\.id))
        #expect(!review.executionAllowed && !review.runtimeClusterIDs.isEmpty)
        model.packageFilter.nameOnly = true
        model.query = "ViT"
        let search = SearchDocument(query: model.query, providers: observation.snapshot.providers)
        #expect(Set(model.filtered.map(\.id)) == Set(search.providers.flatMap(\.packages).compactMap(\.instanceId)))
        model.query = ""
        model.packageFilter.category = .leaves
        #expect(Set(model.filtered.map(\.id)) == Set(observation.graph.leaves().map(\.id)))
        model.packageFilter.category = .duplicates
        let groups = DuplicateAnalyzer.analyze(observation.results)
        #expect(Set(model.filtered.map(\.id)) == Set(groups.flatMap(\.instances).compactMap(\.instanceId)))
        let neighbor = try #require(model.selection)
        #expect(neighbor.duplicateGroups.map(\.reason) == [.crossEnvironment])
        model.packageFilter.cluster = neighbor.node.clusterId
        #expect(model.filtered.count > 1 && model.filtered.allSatisfy { $0.clusterId == neighbor.node.clusterId })
        model.packageFilter.category = .unresolved
        #expect(model.filtered.isEmpty && model.packageID == initialID)
        model.resetPackageSearch()
        #expect(model.filtered.count == projection.report.document.nodes.count)
        let dependencies = projection.transitiveDependencies(of: initialID)
        #expect(dependencies.count > neighbor.dependencies.count)
        #expect(dependencies.map(\.id) == observation.graph.transitiveDependencies(of: initialID).map(\.id))
        let target = try #require(dependencies.last)
        let affected = try #require(observation.graph.removalImpact(of: target.id))
        #expect(projection.affected(by: target.id).map(\.id) == affected.transitiveDependents.map(\.id))
        model.focusDependencies()
        #expect(Set(model.filtered.map(\.id)) == Set(dependencies.map(\.id)).union([initialID]))
        model.selectPackage(target.id)
        #expect(model.packageFilter.dependencyRoot == initialID && model.packageID == target.id)
        model.resetPackageSearch()
        #expect(model.packageID == target.id)
        #expect(projection.sizesRequested)
        #expect(projection.doctor == nil)
    }
}
