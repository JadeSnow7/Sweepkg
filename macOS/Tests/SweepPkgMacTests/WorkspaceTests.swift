import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

// All default desktop tests must extend this suite so fixture I/O shares one serialized scope.
// The planner observes this test PID; concurrent descriptor changes can make activity unknown.
@Suite(.serialized)
struct WorkspaceTests {
    @Test func sampleUsesCoreClassificationsAndScopedRelationships() async throws {
        let workspace = try await WorkspaceData.read(nil)
        let sample = try #require(workspace.source.example)
        let space = try #require(workspace.space)
        #expect(space.isComplete, "\(space.inventory.report.gaps) \(space.disk.report.gaps)")
        let nodes = try #require(space.root.children)
        #expect(Set(nodes.map(\.safety)) == [.safe, .caution, .protected])
        let candidate = try #require(nodes.first { $0.path == sample.cache.path })
        #expect(candidate.safety == .safe && candidate.physicalBytes > 0)
        #expect(!space.inventory.groups(for: candidate.id).isEmpty)
        let graph = try #require(workspace.packages)
        let vite = try #require(graph.neighborhood(of: "sample:web:vite"))
        #expect(Set(vite.dependencies.map(\.name)) == ["esbuild", "rollup", "postcss"])
        #expect(vite.duplicates.map(\.id) == ["sample:studio:vite"])
        #expect(vite.runtime?.id == "sample:brew:node")
        #expect(graph.neighborhood(of: "sample:brew:node")?.providedClusters.count == 2)
        let unknown = try #require(graph.neighborhood(of: "sample:cask:orchid"))
        #expect(unknown.node.ownBytes == nil && graph.report.coverage == .partial)
        let plan = try workspace.source.preview()
        #expect(plan.report.coverage == .complete, "\(plan.report.gaps)")
        let selected = try #require(plan.choices.first)
        #expect(selected.proposed.map(\.resourceID) == [candidate.id], "\(selected.excluded.map(\.reasonCodes))")
        #expect(selected.excluded.contains { $0.grade == "protected" })
        #expect(!plan.report.executionAllowed && !plan.report.document.executionAllowed)
        let again = try workspace.source.preview()
        #expect(again.report.change(since: plan.report) == .unchanged)
        try sample.checkPayload()
    }

    @Test func fixtureEndsWithoutRecursivelyRemovingForeignAdditions() throws {
        var sample: SampleFiles? = try SampleFiles()
        let base = try #require(sample?.base)
        let marker = base.appending(path: "test-owned")
        try Data("separate fixture".utf8).write(to: marker)
        defer { try? FileManager.default.removeItem(at: base) }
        sample = nil
        #expect(try String(contentsOf: marker, encoding: .utf8) == "separate fixture")
        #expect(try FileManager.default.contentsOfDirectory(atPath: base.path) == ["test-owned"])
    }
}
