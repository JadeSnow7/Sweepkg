import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

@MainActor
extension WorkspaceTests {
    @Test func liveLaunchIsScopedAndEachSourceCanFailOrDisconnectIndependently() async throws {
        let files = try SampleFiles()
        let prefix = files.base.appending(path: "fake-prefix")
        let package = prefix.appending(path: "lib/node_modules/example")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: prefix) }
        try Data(#"{"version":"2","dependencies":{"missing":"1"}}"#.utf8).write(to: package.appending(path: "package.json"))
        let scope = LocalScope(workspace: files.base, inventory: .init(prefixes: [prefix]))
        let model = WorkspaceModel(scope: scope)
        model.start(arguments: ["SweepPkg"])
        await model.waitForRequest()
        #expect(!model.isExample && model.data?.source.folder == nil && model.space == nil)
        let graph = try #require(model.graph)
        #expect(graph.report.document.nodes.map(\.name) == ["example"])
        #expect(graph.report.coverage == .partial)
        #expect(graph.report.gaps.contains { $0.code == "unresolved_dependency" })
        #expect(graph.observation?.sizes == nil)
        #expect(graph.observation?.snapshot.generatedAt == graph.report.document.generatedAt)
        let id = try #require(model.packageID)
        model.choose(folder: files.project)
        await model.waitForRequest()
        #expect(model.packageID == id && model.space != nil && model.data?.folderFailure == nil)
        #expect(model.data?.source.display(files.project.path).hasPrefix("工作区/") == true)
        model.preview()
        await model.waitForRequest()
        guard case .preview(let preview) = model.review else { Issue.record("Missing read-only preview"); return }
        #expect(preview.report.gaps.contains { $0.code == "activity_not_queried" })
        model.requestConfirmation()
        model.confirmExample()
        if case .preview = model.review {} else { Issue.record("A live preview must never become executable") }
        model.closeReview()
        try files.checkPayload()
        model.reload()
        model.cancel()
        await model.waitForRequest()
        #expect(model.packageID == id && model.space != nil)
        model.choose(folder: files.base.appending(path: "absent"))
        await model.waitForRequest()
        #expect(model.space == nil && model.data?.folderFailure != nil && model.packageID == id)
        model.panel = .providers
        model.choose(providers: [])
        await model.waitForRequest()
        #expect(model.graph == nil && model.packageID == nil && model.data?.folderFailure != nil)
    }

    @Test func noInputCanBroadenTheWorkspaceOrFollowAnAlias() async throws {
        let files = try SampleFiles()
        let alias = files.base.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: files.project)
        defer { try? FileManager.default.removeItem(at: alias) }
        let scope = LocalScope(workspace: files.base, inventory: .init(prefixes: []))
        for invalid in ["/", files.base.path, files.base.path + "-other", alias.path, "../outside"] {
            let model = WorkspaceModel(scope: scope)
            model.start(arguments: ["SweepPkg", "--folder", invalid])
            await model.waitForRequest()
            #expect(model.space == nil && model.data?.folderFailure != nil)
            #expect(model.graph?.report.coverage == .unavailable && !model.isExample)
        }
        let valid = WorkspaceModel(scope: scope)
        valid.start(arguments: ["SweepPkg", "--folder", files.project.path])
        await valid.waitForRequest()
        #expect(valid.space != nil && valid.graph?.report.coverage == .unavailable)
        #expect(valid.data?.folderFailure == nil)
    }
}
