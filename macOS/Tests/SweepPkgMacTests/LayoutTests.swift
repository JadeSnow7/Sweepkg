import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

extension WorkspaceTests {
    @Test func areasAndIDsRemainStableAcrossInputOrderingAndWindowSizes() async throws {
        let data = try await WorkspaceData.read(nil)
        let space = try #require(data.space)
        let nodes = try #require(space.root.children)
        #expect(TreemapTile.arrange(nodes, in: .zero).isEmpty)
        for size in [CGSize(width: 450, height: 310), CGSize(width: 652, height: 421), CGSize(width: 320, height: 600)] {
            let bounds = CGRect(origin: .zero, size: size)
            let tiles = TreemapTile.arrange(nodes, in: bounds)
            let reversed = TreemapTile.arrange(nodes.reversed(), in: bounds)
            #expect(tiles.map(\.id) == reversed.map(\.id) && tiles.map(\.rect) == reversed.map(\.rect))
            let total = nodes.reduce(Int64(0)) { $0 + $1.physicalBytes }
            #expect(tiles.count == nodes.count { $0.physicalBytes > 0 })
            for tile in tiles {
                let area = tile.rect.width * tile.rect.height / (size.width * size.height)
                #expect(abs(area - Double(tile.node.physicalBytes) / Double(total)) < 0.000001)
                #expect(bounds.insetBy(dx: -0.001, dy: -0.001).contains(tile.rect))
                for other in tiles where tile.id != other.id {
                    #expect(tile.rect.insetBy(dx: 0.0001, dy: 0.0001).intersection(other.rect).isNull)
                }
            }
        }
    }

    @Test func galaxyPreservesEndpointsAndFiltersOnlyVisibleEdges() async throws {
        let workspace = try await WorkspaceData.read(nil)
        let projection = try #require(workspace.packages)
        let graph = projection.report.document
        let size = CGSize(width: 620, height: 440)
        let layout = GalaxyLayout(graph: graph, matches: graph.nodes, selection: nil, size: size)
        let changed = GalaxyLayout(graph: graph, matches: graph.nodes.reversed(), selection: "sample:studio:vite", size: size)
        #expect(!layout.limited)
        #expect(layout.stars.map(\.id) == changed.stars.map(\.id))
        #expect(layout.stars.map(\.center) == changed.stars.map(\.center))
        #expect(layout.links.count == graph.edges.count + graph.clusterLinks.count)
        for edge in graph.edges {
            let link = try #require(layout.links.first { $0.id == edge.id })
            #expect(link.from.id == edge.source && link.targetID == edge.target)
            #expect(link.kind == (edge.kind == .dependsOn ? .dependency : .duplicate))
        }
        for edge in graph.clusterLinks {
            let link = try #require(layout.links.first { $0.id == edge.id })
            #expect(link.kind == .runtime && link.from.id == edge.sourceNodeId)
            #expect(link.targetID == edge.targetClusterId)
            #expect(layout.groups.contains { $0.id == edge.targetClusterId && $0.heading == link.end })
            #expect(!layout.stars.contains { $0.id == edge.targetClusterId })
        }
        let matches = graph.nodes.filter { $0.name == "vite" }
        let filtered = GalaxyLayout(graph: graph, matches: matches, selection: nil, size: size)
        #expect(filtered.stars.count == 2 && filtered.links.map(\.kind) == [.duplicate])
        #expect(Set(filtered.stars.map(\.id)) == Set(matches.map(\.instanceId)))
        #expect(projection.neighborhood(of: "sample:web:vite")?.dependencies.count == 3)
    }

    @Test func unevenClustersKeepAllInstancesWhenWithinCapacity() async throws {
        let nodes = (0..<75).map { n in
            Package(name: "p\(n)", version: "1", providerID: "homebrew_cask",
                    environmentId: n < 74 ? "a" : "b", instanceId: "id-\(n)")
        }
        let scan = PackageScanResult(providerID: "homebrew_cask", displayName: "Cask", status: .ok, packages: nodes)
        let graph = try await PackageGraphAnalyzer().report(results: [scan], includeSizes: false).document
        let layout = GalaxyLayout(graph: graph, matches: graph.nodes, selection: nil, size: CGSize(width: 600, height: 345))
        #expect(layout.stars.count == 75 && layout.limited == false)
    }

    @Test func selectionRemainsDrawableWhenGraphExceedsBudget() async throws {
        let nodes = (0..<175).map { n in
            Package(name: "p\(n)", version: "1", providerID: "homebrew_cask",
                    environmentId: "source-\(n % 11)", instanceId: "id-\(n)")
        }
        let scan = PackageScanResult(providerID: "homebrew_cask", displayName: "Cask", status: .ok, packages: nodes)
        let report = try await PackageGraphAnalyzer().report(results: [scan], includeSizes: false)
        let graph = report.document
        let layout = GalaxyLayout(graph: graph, matches: graph.nodes, selection: "id-97", size: CGSize(width: 600, height: 345))
        #expect(layout.limited && layout.stars.count <= GalaxyLayout.maxStars)
        #expect(layout.groups.count <= GalaxyLayout.maxGroups)
        #expect(layout.stars.contains { $0.id == "id-97" })
        #expect(graph.nodes.count == nodes.count && graph.clusters.count == 11)
        #expect(desktopBytes(nil) == "未知" && desktopBytes(0) == "0 B")
    }
}
