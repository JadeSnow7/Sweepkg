import Foundation
import SweepPkgCore
import SweepPkgPresentation
import Testing
@testable import SweepPkgMac

@MainActor
extension WorkspaceTests {
    private func loaded() async throws -> WorkspaceModel {
        let model = WorkspaceModel()
        model.load()
        await model.waitForRequest()
        _ = try #require(model.data, "\(model.message ?? "No result")")
        return model
    }

    @Test func selectionPersistsAcrossNavigationAndObservationChanges() async throws {
        let model = try await loaded()
        let sample = try #require(model.data?.source.example)
        let root = try #require(model.space?.root)
        let build = try #require(root.children?.first { $0.name == ".build" })
        model.reveal(build.id)
        #expect(model.page == .space && model.diskID == build.id)
        model.browse(build.id)
        #expect(model.folderID == build.id && model.folder?.children.count == 3)
        let leaf = try #require(model.folder?.children.first)
        model.browse(leaf.id)
        #expect(model.folderID == build.id)
        model.returnTo(root.id)
        #expect(model.folderID == root.id && model.diskID == build.id)
        let folded = try #require(root.children?.first { $0.isCollapsedOther == true })
        model.browse(folded.id)
        #expect(model.folderID == root.id)
        model.page = .packages
        model.query = "vite"
        #expect(model.filtered.count == 2)
        model.selectPackage("sample:studio:vite")
        for mode in PackageMode.allCases {
            model.packageMode = mode
            #expect(model.selection?.node.environmentLabel == "Studio" && model.query == "vite")
        }
        model.query = "No matches"
        #expect(model.filtered.isEmpty && model.packageID == "sample:studio:vite")
        model.reload()
        await model.waitForRequest()
        #expect(model.packageID == "sample:studio:vite" && model.diskID == build.id)
        model.load()
        model.cancel()
        #expect(model.busy == nil && model.message?.contains("已取消") == true)
        #expect(model.data?.source.example === sample)
        try sample.checkPayload()
    }

    @Test func confirmationIsSeparateFromReviewAndVerification() async throws {
        let model = try await loaded()
        let sample = try #require(model.data?.source.example)
        let protected = try Data(contentsOf: sample.protectedSource)
        model.preview()
        await model.waitForRequest()
        guard case .preview(let preview) = model.review else {
            Issue.record("Missing preview \(model.message ?? "")")
            return
        }
        #expect(model.data?.eligible(for: preview) == true, "\(preview.report.gaps) \(preview.choices.first?.excluded.map(\.reasonCodes) ?? [])")
        model.confirmExample()
        try sample.checkPayload()
        model.requestConfirmation()
        model.closeReview()
        model.confirmExample()
        try sample.checkPayload()
        #expect(model.review == nil && model.panel == nil)
        model.preview()
        await model.waitForRequest()
        model.requestConfirmation()
        model.confirmExample()
        model.confirmExample()
        model.closeReview()
        #expect(model.review?.canDismiss == false)
        await model.waitForRequest()
        guard case .executed(let receipt) = model.review else {
            if case .stopped(let message) = model.review { Issue.record("Stopped: \(message)") }
            else { Issue.record("No receipt") }
            return
        }
        #expect(model.space == nil && !FileManager.default.fileExists(atPath: sample.file.path))
        #expect(FileManager.default.fileExists(atPath: sample.cache.path))
        #expect(try Data(contentsOf: sample.protectedSource) == protected)
        model.measure()
        await model.waitForRequest()
        guard case .measured(_, let result) = model.review else {
            Issue.record("Missing verification \(model.message ?? "")")
            return
        }
        #expect(result.integrity.passed && result.integrity.checkedProtectedFileCount == 1)
        #expect(result.footprintReducedBytes == receipt.before.totalFootprintBytes && result.footprintReducedBytes > 0)
        #expect(result.volumeDeltas.first?.availableDeltaBytes == nil)
        #expect(result.report.coverage == .partial)
        #expect(model.space != nil)
        model.closeReview()
        model.preview()
        await model.waitForRequest()
        if case .preview(let plan) = model.review { #expect(model.data?.eligible(for: plan) == false) }
    }

    @Test func cancelledMeasurementKeepsTheReceiptAndRetryObservesNewBytes() async throws {
        let model = try await loaded()
        let sample = try #require(model.data?.source.example)
        model.preview()
        await model.waitForRequest()
        model.requestConfirmation()
        model.confirmExample()
        await model.waitForRequest()
        guard case .executed(let receipt) = model.review else {
            Issue.record("Expected the one-file sample receipt")
            return
        }
        model.measure()
        #expect(model.busy != nil)
        model.cancel()
        #expect(model.busy == nil && model.message?.contains("已取消") == true)
        guard case .executed = model.review else {
            Issue.record("Cancelling verification must keep the executed receipt")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: sample.file.path))
        model.measure()
        await model.waitForRequest()
        guard case .measured(_, let first) = model.review else {
            Issue.record("Expected initial verification")
            return
        }
        #expect(first.report.document.footprintAfterBytes == 0 && model.message == nil)
        // A new synthetic target makes a stale second result observable, even within
        // one timestamp tick. Re-reading must leave this replacement in place.
        let replacement = Data(repeating: 57, count: 64 * 1_024)
        try replacement.write(to: sample.file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: sample.file) }
        model.measure()
        #expect(model.busy != nil)
        await model.waitForRequest()
        guard case .measured(_, let second) = model.review else {
            Issue.record("Expected repeat verification")
            return
        }
        #expect(model.busy == nil && model.message == nil)
        #expect(second.report.document.beforeAt == receipt.before.generatedAt)
        #expect(second.report.document.footprintBeforeBytes == first.report.document.footprintBeforeBytes)
        #expect(second.report.document.footprintAfterBytes > 0)
        #expect(second.footprintReducedBytes < first.footprintReducedBytes && second.integrity.passed)
        #expect(try Data(contentsOf: sample.file) == replacement)
    }

    @Test func aNewFileOrLinkCannotReuseConsent() async throws {
        for kind in ["replacement", "hardlink", "symlink", "addition", "protection"] {
            let model = try await loaded()
            let sample = try #require(model.data?.source.example)
            defer { try? FileManager.default.removeItem(at: sample.base) }
            model.preview()
            await model.waitForRequest()
            model.requestConfirmation()
            let fm = FileManager.default
            let other = sample.base.appending(path: "control")
            try Data("keep".utf8).write(to: other)
            switch kind {
            case "replacement":
                try Data("changed".utf8).write(to: sample.file, options: .atomic)
            case "hardlink":
                try fm.linkItem(at: sample.file, to: sample.base.appending(path: "alias"))
            case "symlink":
                try fm.removeItem(at: sample.file)
                try fm.createSymbolicLink(at: sample.file, withDestinationURL: other)
            case "addition":
                try Data("extra".utf8).write(to: sample.cache.appending(path: "extra"))
            default:
                try Data("new".utf8).write(to: sample.protectedSource)
            }
            model.confirmExample()
            await model.waitForRequest()
            if case .stopped = model.review {} else { Issue.record("Expected a stop for \(kind)") }
            #expect(fm.fileExists(atPath: sample.file.path))
            #expect(try Data(contentsOf: other) == Data("keep".utf8))
        }
    }

    @Test func localSourcesNeverAcquireTheSampleCapability() async throws {
        let model = try await loaded()
        let sample = try #require(model.data?.source.example)
        let source = try #require(model.data?.source)
        let plan = try source.preview()
        let local = WorkspaceData(source: .local(folder: sample.project, providers: []),
                                  space: model.space, packages: model.graph)
        #expect(!local.eligible(for: plan))
        try sample.checkPayload()
    }
}
