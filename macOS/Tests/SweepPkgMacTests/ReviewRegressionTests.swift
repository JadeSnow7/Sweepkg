import Darwin
import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

extension WorkspaceTests {
    @Test func unavailablePartialAndZeroAreDistinct() throws {
        let sample = try SampleFiles()
        let location = sample.base.appending(path: "empty")
        let missing = sample.base.appending(path: "not-created")
        let inspector = ProjectSpaceInspector()
        let unavailable = InventoryProjection(try inspector.inventory(root: missing.path))
        #expect(unavailable.report.coverage == .unavailable)
        #expect(unavailable.occupancy.bytes == nil && desktopBytes(unavailable.occupancy.bytes) == "未知")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: location) }
        let empty = InventoryProjection(try inspector.inventory(root: location.path))
        #expect(empty.report.coverage == .complete)
        var directoryInfo = stat()
        try #require(lstat(location.path, &directoryInfo) == 0)
        let directoryBytes = Int64(directoryInfo.st_blocks) * 512
        #expect(empty.occupancy.bytes == directoryBytes)
        #expect(desktopBytes(0) == "0 B")
        if directoryBytes == 0 { #expect(desktopBytes(empty.occupancy.bytes) == "0 B") }
        try Data(repeating: 11, count: 48_000).write(to: location.appending(path: "fixture"))
        try FileManager.default.createSymbolicLink(at: location.appending(path: "alias"), withDestinationURL: missing)
        let partial = InventoryProjection(try inspector.inventory(root: location.path))
        #expect(partial.report.coverage == .partial)
        #expect(partial.occupancy.label.contains("部分数据"))
        #expect(partial.occupancy.bytes == partial.accounting.footprintBytes && partial.accounting.footprintBytes > 0)
    }

    @MainActor @Test func selectingASyntheticFolderDropsTheSampleAndDoesNotStartPackageQueries() async throws {
        let files = try SampleFiles()
        let model = WorkspaceModel(scope: .init(workspace: files.base))
        model.load()
        await model.waitForRequest()
        #expect(model.isExample && model.graph != nil)
        model.choose(folder: files.project)
        await model.waitForRequest()
        #expect(!model.isExample && model.graph == nil && model.data?.source.providers == [])
        #expect(model.space?.root.path == files.project.path)
        let template = try WorkspaceSource.example(files).preview()
        #expect(model.data?.eligible(for: template) == false)
        model.confirmExample()
        try files.checkPayload()
    }

    @MainActor @Test func rootGroupRevealsTheRootRatherThanAnUnrelatedChild() async throws {
        let model = WorkspaceModel()
        model.load()
        await model.waitForRequest()
        let space = try #require(model.space)
        let row = try #require(space.inventory.groups(for: space.root.id).first)
        model.page = .space
        model.spaceMode = .projects
        model.selectGroup(row.id)
        model.reveal(row.resourceID)
        #expect(model.folderID == space.root.id && model.diskID == space.root.id)
        #expect(model.diskItem?.node.safety == .protected && model.diskItem?.path == row.source)
        model.reload()
        await model.waitForRequest()
        #expect(model.diskID == space.root.id)
    }
}
