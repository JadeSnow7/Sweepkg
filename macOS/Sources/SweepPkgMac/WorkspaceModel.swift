// Three-page navigation and review flow adapted from SwiftSweep DesktopModel /
// DesktopRootView. See doc/unification/assets.md for provenance and differences.
import Foundation
import Observation
import SweepPkgCore
import SweepPkgPresentation

enum DesktopPage: String, CaseIterable, Identifiable {
    case overview = "概览", space = "开发空间", packages = "软件包"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .space: "internaldrive"
        case .packages: "shippingbox"
        }
    }
}

enum SpaceMode: String, CaseIterable { case map = "分块图", list = "列表", projects = "按项目" }
enum PackageMode: String, CaseIterable { case list = "列表", dependencies = "依赖", galaxy = "星图" }
enum Panel: String, Identifiable {
    case coverage, providers, review, doctor, comparison, estimate, spaceSettings
    var id: Self { self }
}

/// Only the explicit confirmation transition can mint this in-process, single-use input.
/// Neither the approval nor a sample's file handles can be decoded from a report.
struct ExampleConfirmation: Sendable {
    let workspace: WorkspaceData
    let plan: PlanProjection
    fileprivate init(workspace: WorkspaceData, plan: PlanProjection) {
        self.workspace = workspace
        self.plan = plan
    }
}

@MainActor @Observable
final class WorkspaceModel {
    private(set) var data: WorkspaceData?
    private(set) var busy: String?
    private(set) var review: ReviewState?
    var message: String?
    var panel: Panel?
    var page: DesktopPage = .overview
    var spaceMode: SpaceMode = .map
    var spaceFilter: SpaceFilter = .all
    private(set) var estimateIDs = Set<String>()
    // Resource IDs follow paths. Remember the explicitly protected kind even
    // if a refresh hides the path or replaces the file with a directory.
    private var protectedDirectoryByID = [String: Bool]()
    var protectedIDs: Set<String> { Set(protectedDirectoryByID.keys) }
    private static let protectionWarning = "保护项不可见或文件类型已变，已暂停预览。请恢复原范围或重新选择保护项。"
    private(set) var estimateResult: EstimateProjection?
    var packageMode: PackageMode = .list
    var query = ""
    private(set) var folderID: String?
    private(set) var diskID: String?
    private(set) var groupID: String?
    private(set) var packageID: String?

    let scope: LocalScope
    init(scope: LocalScope = .init()) { self.scope = scope }

    private let session = ObservationSession<WorkspaceRead>()
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    var isExample: Bool { data?.source.example != nil }
    var locked: Bool { busy != nil || review?.canDismiss == false }
    var space: SpaceData? { data?.space }
    var folder: DiskProjection.Item? { folderID.flatMap { space?.disk[$0] } }
    var group: ProjectSpaceResource? { space?.inventory.rows.first { $0.id == groupID } }
    var diskItem: DiskProjection.Item? {
        let id = spaceMode == .projects ? group?.resourceID : diskID
        return id.flatMap { space?.disk[$0] }
    }
    var graph: PackageProjection? { data?.packages }
    var selection: PackageProjection.Neighborhood? { packageID.flatMap { graph?.neighborhood(of: $0) } }

    private(set) var baseline: SnapshotDocument?

    func pinBaseline() {
        guard !locked, let observation = graph?.observation, observation.report.coverage != .unavailable else { return }
        baseline = observation.snapshot
        message = "本次软件包记录已设为内存基线。重新读取后，可比较变化。"
    }

    func clearBaseline() { baseline = nil }

    var packageFilter = PackageFilter()
    var filtering: Bool { !query.isEmpty || packageFilter != PackageFilter() }

    var filtered: [GraphNode] {
        guard let graph else { return [] }
        return packageFilter.apply(to: graph, query: packageFilter.nameOnly ? query : query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func resetPackageSearch() {
        query = ""
        packageFilter = .init()
    }

    func load(_ source: WorkspaceSource? = nil) {
        guard panel == nil, review == nil else { return }
        read("正在读取") { .loaded(try await WorkspaceData.read(source)) }
    }

    /// Normal launches never enter the demonstration implicitly, including after a
    /// cancelled or failed first read. --folder takes one absolute workspace child.
    func start(arguments: [String] = CommandLine.arguments) {
        guard data == nil, !locked, panel == nil else { return }
        var folder: URL?
        if let index = arguments.firstIndex(of: "--folder") {
            let path = arguments.dropFirst(index + 1).first ?? ""
            folder = path.hasPrefix("/") ? URL(fileURLWithPath: path, isDirectory: true) : scope.workspace
        }
        load(.local(folder: folder, providers: LocalPackageInventory.providers, options: .init(scope: scope)))
    }

    func reload() {
        if let source = data?.source { load(source) }
        else { start() }
    }

    func choose(folder: URL?) {
        guard panel == nil, !locked, review == nil else { return }
        let previous = isExample ? nil : data
        let source = WorkspaceSource.local(folder: folder, providers: previous?.source.providers ?? [],
                                            options: previous?.source.options ?? .init(scope: scope))
        read(folder == nil ? "正在断开目录" : "正在读取所选文件夹") {
            .loaded(try await WorkspaceData.read(source, retaining: previous, updating: .folder))
        }
    }

    func choose(providers: [String], metadataOnly: Bool = true, includeSizes: Bool = false) {
        guard panel == .providers, !locked, review == nil,
              !providers.isEmpty || data?.source.providers.isEmpty == false else { return }
        panel = nil
        let previous = isExample ? nil : data
        var options = previous?.source.options ?? ReadOptions(scope: scope)
        options.metadataOnly = metadataOnly
        options.includeSizes = includeSizes
        let source = WorkspaceSource.local(folder: previous?.source.folder, providers: providers, options: options)
        read("正在更新软件包来源") {
            .loaded(try await WorkspaceData.read(source, retaining: previous, updating: .packages))
        }
    }

    func preview() {
        guard let data, let space = data.space, !locked, panel == nil, review == nil else { return }
        guard acceptsProtection(in: space) else { message = Self.protectionWarning; return }
        let protected = protectedIDs
        read("正在核对清理范围") { .preview(try data.preview(protectedIDs: protected)) }
    }

    func requestConfirmation() {
        guard panel == .review, case .preview(let plan) = review, data?.eligible(for: plan) == true else { return }
        review = .confirmation(plan)
    }

    func confirmExample() {
        guard panel == .review, case .confirmation(let plan) = review,
              let data, let sample = data.source.example, data.eligible(for: plan) else { return }
        let input = ExampleConfirmation(workspace: data, plan: plan)
        review = .executing
        task = Task {
            do {
                let receipt = try await sample.run(input)
                // Never present a stale map as the result of execution.
                self.data = WorkspaceData(source: data.source, space: nil, packages: data.packages)
                review = .executed(receipt)
            } catch {
                review = .stopped(error.localizedDescription)
            }
        }
    }

    func measure() {
        guard panel == .review, !locked else { return }
        let receipt: ExampleReceipt
        switch review {
        case .executed(let previous), .measured(let previous, _): receipt = previous
        default: return
        }
        read("正在复测示例文件") {
            let result = try await receipt.verify()
            return .verified(receipt, result, try receipt.source.readSpace())
        }
    }

    func closeReview() {
        guard let review, review.canDismiss else { return }
        if busy != nil { cancel() }
        self.review = nil
        panel = nil
        switch review {
        case .executed, .stopped: reload()
        case .preview, .confirmation: message = "已取消预览，未执行清理。"
        default: break
        }
    }

    func cancel() {
        guard busy != nil else { return }
        revision &+= 1
        task?.cancel()
        task = nil
        busy = nil
        message = "已取消读取，保留上次结果。"
    }

    /// Used by the native window harness and tests to wait for the same user-facing request.
    func waitForRequest() async { await task?.value }

    private func read(_ text: String, _ request: @escaping @Sendable () async throws -> WorkspaceRead) {
        revision &+= 1
        let ticket = revision
        task?.cancel()
        busy = text
        message = nil
        task = Task { [weak self, session] in
            do {
                let result = try await session.load(request)
                guard let self, ticket == self.revision else { return }
                self.busy = nil
                switch result {
                case .loaded(let value):
                    self.install(value)
                case .estimate(let result):
                    self.estimateResult = result
                    self.panel = .estimate
                case .preview(let plan):
                    self.review = .preview(plan)
                    self.panel = .review
                case .verified(let receipt, let projection, let space):
                    self.install(WorkspaceData(source: receipt.source, space: space, packages: self.data?.packages))
                    self.review = .measured(receipt, projection)
                }
            } catch {
                guard let self, ticket == self.revision else { return }
                self.busy = nil
                self.message = error is CancellationError ? "已取消读取。" : "读取失败 · " + error.localizedDescription
            }
        }
    }

    private func install(_ value: WorkspaceData) {
        if isExample != (value.source.example != nil) { clearBaseline() }
        if isExample != (value.source.example != nil) || value.packages == nil { resetPackageSearch() }
        estimateResult = nil
        if data?.source.folder != value.source.folder || isExample != (value.source.example != nil) {
            clearEstimates()
            clearProtection()
            spaceFilter = .all
        } else if let space = value.space {
            let eligible = estimateIDs.filter { id in
                guard let previous = self.space?.disk[id], let item = space.disk[id] else { return false }
                return item.selectable && previous.node.isDirectory == item.node.isDirectory
            }
            if eligible != estimateIDs { message = "部分待估算项不可见或文件类型已变，已从估算中移除。" }
            estimateIDs = eligible
            if !acceptsProtection(in: space) { message = Self.protectionWarning }
        }
        data = value
        if graph?.sizesRequested != true { packageFilter.sizeOrder = nil }
        if let id = packageFilter.dependencyRoot, graph?.neighborhood(of: id) == nil { packageFilter.dependencyRoot = nil }
        if let id = packageFilter.cluster, graph?.report.document.clusters.contains(where: { $0.id == id }) != true {
            packageFilter.cluster = nil
        }
        if let provider = packageFilter.provider, graph?.observation?.results.contains(where: { $0.providerID == provider }) != true {
            packageFilter.provider = nil
        }
        if folder?.mayBrowse != true { folderID = space?.root.id }
        if diskID != folderID && !visible(diskID) { diskID = folder?.children.first?.id }
        if group == nil { groupID = space?.inventory.rows.first?.id }
        if selection == nil {
            let exampleID = "sample:web:vite"
            packageID = isExample && graph?.neighborhood(of: exampleID) != nil
                ? exampleID : graph?.report.document.nodes.first?.id
        }
    }

    private func visible(_ id: String?) -> Bool {
        folder?.children.contains { $0.id == id } == true
    }

    func selectDisk(_ id: String) {
        guard visible(id) else { return }
        diskID = id
        groupID = space?.inventory.groups(for: id).first?.id ?? groupID
    }

    func browse(_ id: String) {
        guard visible(id), let child = space?.disk[id], child.mayBrowse, child.node.children != nil else { return }
        spaceFilter = .all
        folderID = id
        diskID = child.children.first?.id
    }

    func returnTo(_ id: String) {
        guard let current = folderID, let trail = space?.disk.breadcrumbs(to: current),
              let index = trail.firstIndex(where: { $0.id == id }), index + 1 < trail.count else { return }
        spaceFilter = .all
        folderID = id
        selectDisk(trail[index + 1].id)
    }

    func reveal(_ id: String) {
        guard let item = space?.disk[id] else { return }
        page = .space
        spaceFilter = .all
        spaceMode = .map
        folderID = item.parentID ?? item.id
        diskID = id
    }

    func selectGroup(_ id: String) {
        guard let row = space?.inventory.rows.first(where: { $0.id == id }) else { return }
        groupID = id
        if let item = space?.disk[row.resourceID] {
            folderID = item.parentID ?? item.id
            diskID = item.id
        }
    }

    func focusDependencies() {
        guard let selection, !selection.dependencies.isEmpty else { return }
        resetPackageSearch()
        packageFilter.dependencyRoot = selection.node.id
    }

    func focusPackage(_ id: String) {
        guard graph?.neighborhood(of: id) != nil else { return }
        if !filtered.contains(where: { $0.id == id }) { resetPackageSearch() }
        selectPackage(id)
    }

    func selectPackage(_ id: String) {
        guard graph?.neighborhood(of: id) != nil else { return }
        packageID = id
    }
}

extension WorkspaceModel {
    func toggleEstimate(_ id: String) {
        guard !locked, panel == nil, !isExample, space?.disk[id]?.selectable == true else { return }
        if !estimateIDs.insert(id).inserted { estimateIDs.remove(id) }
        estimateResult = nil
    }

    private func acceptsProtection(in space: SpaceData) -> Bool {
        protectedDirectoryByID.allSatisfy { id, wasDirectory in
            guard let item = space.disk[id] else { return false }
            return item.selectable && item.node.isDirectory == wasDirectory
        }
    }

    func toggleProtection(_ id: String) {
        guard !locked, panel == nil, !isExample, let space, let item = space.disk[id], item.selectable else { return }
        if protectedDirectoryByID.removeValue(forKey: id) == nil {
            protectedDirectoryByID[id] = item.node.isDirectory
        }
        if message == Self.protectionWarning && acceptsProtection(in: space) { message = nil }
    }

    func clearEstimates() {
        estimateIDs.removeAll()
        estimateResult = nil
    }

    func clearProtection() {
        protectedDirectoryByID.removeAll()
        if message == Self.protectionWarning { message = nil }
    }

    func estimate() {
        guard let data, !isExample, !locked, panel == nil, !estimateIDs.isEmpty else { return }
        let ids = estimateIDs
        read("正在联合估算") { .estimate(try data.estimate(ids: ids)) }
    }

    func configureSpace(_ settings: ReadOptions) {
        guard let previous = data, let folder = previous.source.folder, !isExample,
              !locked, panel == .spaceSettings, settings.valid else { return }
        panel = nil
        var options = previous.source.options
        options.depth = settings.depth
        options.children = settings.children
        options.minimumPercent = settings.minimumPercent
        options.goalBytes = settings.goalBytes
        options.preserveDays = settings.preserveDays
        let source = WorkspaceSource.local(folder: folder, providers: previous.source.providers, options: options)
        read("正在更新开发空间") {
            .loaded(try await WorkspaceData.read(source, retaining: previous, updating: .folder))
        }
    }
}
