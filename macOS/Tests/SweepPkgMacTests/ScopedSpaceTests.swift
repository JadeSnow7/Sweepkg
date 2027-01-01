import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

@MainActor
extension WorkspaceTests {
    @Test func jointEstimateAndProtectedPreviewShareTheObservedIDs() async throws {
        let files = try SampleFiles()
        let model = WorkspaceModel(scope: .init(workspace: files.base, inventory: .init(prefixes: [])))
        model.choose(folder: files.project)
        await model.waitForRequest()
        let space = try #require(model.space)
        let cache = try #require(space.root.children?.first { $0.path == files.cache.path })
        let file = try #require(cache.children?.first { $0.path == files.file.path })
        let remainder = try #require(space.root.children?.first { $0.isCollapsedOther == true })
        model.toggleEstimate(remainder.id)
        model.toggleProtection("unrecognized")
        #expect(model.estimateIDs.isEmpty && model.protectedIDs.isEmpty)
        model.toggleEstimate(cache.id)
        model.toggleEstimate(file.id)
        model.toggleProtection(cache.id)
        #expect(model.protectedIDs == [cache.id])
        model.estimate()
        await model.waitForRequest()
        let estimate = try #require(model.estimateResult)
        let reference = try ReclaimEstimator(volumeCollector: .localMetadata).report(paths: [files.file.path, files.cache.path])
        #expect(estimate.footprintBytes == reference.document.totalFootprintBytes)
        #expect(estimate.estimatedBytes == reference.document.spaceAccounting.estimatedImmediateReclaimBytes)
        #expect(estimate.targets.count == 2 && model.panel == .estimate)
        model.panel = nil
        model.panel = .spaceSettings
        var options = try #require(model.data?.source.options)
        options.goalBytes = 18_000_000
        options.preserveDays = 5
        options.minimumPercent = 0
        model.configureSpace(options)
        await model.waitForRequest()
        model.preview()
        await model.waitForRequest()
        guard case .preview(let preview) = model.review else { Issue.record("Missing preview"); return }
        let scope = preview.report.document.scope
        #expect(preview.choices.first?.plan.goalBytes == options.goalBytes && scope.preserveRecentDays == 5)
        #expect(scope.protect == [files.cache.path] && preview.report.executionAllowed == false)
        #expect(preview.choices.flatMap(\.excluded).contains { $0.reasonCodes.contains("user_protected") })
        model.closeReview()
        model.choose(folder: nil)
        await model.waitForRequest()
        #expect(model.space == nil && model.protectedIDs.isEmpty && model.estimateIDs.isEmpty)
        try files.checkPayload()
    }

    @Test func groupsWithOneDirectorySelectTheFullObservedDirectoryOnce() async throws {
        let files = try SampleFiles()
        let model = WorkspaceModel(scope: .init(workspace: files.base, inventory: .init(prefixes: [])))
        model.choose(folder: files.project)
        await model.waitForRequest()
        model.spaceMode = .projects
        let space = try #require(model.space)
        let rows = space.inventory.rows.filter { $0.resourceID == space.root.id }
        let sources = try #require(rows.first { $0.category == "source" })
        let others = try #require(rows.first { $0.category == "unknown" })
        model.selectGroup(sources.id)
        #expect(model.diskItem?.node.physicalBytes == space.root.physicalBytes)
        #expect(sources.footprintBytes < space.root.physicalBytes)
        model.toggleEstimate(sources.resourceID)
        model.selectGroup(others.id)
        #expect(model.groupID != sources.id && model.diskItem?.id == sources.resourceID)
        #expect(model.estimateIDs == [others.resourceID])
        model.estimate()
        await model.waitForRequest()
        let estimate = try #require(model.estimateResult)
        #expect(estimate.targets.map(\.path) == [files.project.path])
        try files.checkPayload()
    }

    @Test func changedFileTypesCannotExpandASelectionOrSilentlyNarrowIt() async throws {
        let files = try SampleFiles()
        let path = files.project.appending(path: "test-type")
        defer { try? FileManager.default.removeItem(at: path) }
        let source = WorkspaceSource.local(folder: files.project, providers: [],
            options: .init(scope: .init(workspace: files.base), children: 256, minimumPercent: 0))
        try Data("sample".utf8).write(to: path, options: .withoutOverwriting)
        let regular = try await WorkspaceData.read(source)
        let id = try #require(regular.space?.root.children?.first { $0.path == path.path }?.id)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        #expect(throws: LocalScope.Failure.self) { try regular.estimate(ids: [id]) }
        #expect(throws: LocalScope.Failure.self) { try regular.preview(protectedIDs: [id]) }
        let directory = try await WorkspaceData.read(source)
        let folderID = try #require(directory.space?.root.children?.first { $0.path == path.path }?.id)
        try FileManager.default.removeItem(at: path)
        try Data("sample".utf8).write(to: path, options: .withoutOverwriting)
        #expect(throws: LocalScope.Failure.self) { try directory.estimate(ids: [folderID]) }
        #expect(throws: LocalScope.Failure.self) { try directory.preview(protectedIDs: [folderID]) }
        try files.checkPayload()
    }

    @Test(arguments: [true, false])
    func refreshDoesNotRetargetSelectionAfterFileTypeChanges(wasDirectory: Bool) async throws {
        let files = try SampleFiles()
        let target = files.project.appending(path: "changing-kind")
        let fm = FileManager.default
        defer { try? fm.removeItem(at: target) }
        func put(directory: Bool) throws {
            if directory { try fm.createDirectory(at: target, withIntermediateDirectories: false) }
            else { try Data("synthetic".utf8).write(to: target, options: .withoutOverwriting) }
        }
        try put(directory: wasDirectory)
        let scope = LocalScope(workspace: files.base, inventory: .init(prefixes: []))
        let model = WorkspaceModel(scope: scope)
        model.load(.local(folder: files.project, providers: [],
                          options: .init(scope: scope, children: 256, minimumPercent: 0)))
        await model.waitForRequest()
        let id = try #require(model.space?.root.children?.first { $0.path == target.path }?.id)
        model.toggleEstimate(id)
        model.toggleProtection(id)
        model.reload()
        await model.waitForRequest()
        #expect(model.estimateIDs == [id] && model.protectedIDs == [id])

        try fm.removeItem(at: target)
        try put(directory: !wasDirectory)
        for _ in 0..<2 {
            model.reload()
            await model.waitForRequest()
            #expect(model.space?.disk[id]?.node.isDirectory == !wasDirectory)
            #expect(model.estimateIDs.isEmpty && model.protectedIDs == [id])
            #expect(model.message?.contains("保护") == true)
            model.preview()
            await model.waitForRequest()
            #expect(model.review == nil && model.panel == nil)
        }

        // An explicit new selection adopts the new type and restores a preview.
        model.toggleProtection(id)
        model.toggleProtection(id)
        model.preview()
        await model.waitForRequest()
        guard case .preview(let preview) = model.review else { Issue.record("Missing renewed preview"); return }
        #expect(preview.report.document.scope.protect == [target.path])
        #expect(!preview.report.executionAllowed)
        try files.checkPayload()
    }

    @Test func replacedTargetsAndEscapingPathsAreRefusedBeforeMeasurement() async throws {
        let files = try SampleFiles()
        let folder = files.project.appending(path: "new-test-folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = WorkspaceSource.local(folder: files.project, providers: [],
            options: .init(scope: .init(workspace: files.base), children: 256, minimumPercent: 0))
        let value = try await WorkspaceData.read(source)
        let id = try #require(value.space?.root.children?.first { $0.name == "new-test-folder" }?.id)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: files.base)
        #expect(throws: LocalScope.Failure.self) { try value.estimate(ids: [id]) }
        #expect(throws: LocalScope.Failure.self) { try value.preview(protectedIDs: [id]) }
        #expect(throws: LocalScope.Failure.self) { try value.preview(protectedIDs: [files.project.path + "/../other"]) }
        try files.checkPayload()
    }
}
