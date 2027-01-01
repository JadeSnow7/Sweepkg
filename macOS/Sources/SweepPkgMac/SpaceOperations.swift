import Foundation
import SweepPkgCore
import SweepPkgPresentation

enum SpaceFilter: String, CaseIterable {
    case all = "全部"
    case safe = "低风险"
    case caution = "需检查"
    case protected = "受保护"
    case artifact = "构建产物"
    case cache = "缓存"
    case packages = "包与依赖"
    case git = "Git 资源"
    case selected = "待估算"
    case preserved = "已选保护"

    func matches(_ node: DiskTreeNode?, resourceID: String, row: ProjectSpaceResource? = nil,
                 selected: Set<String>, preserved: Set<String>) -> Bool {
        switch self {
        case .all: true
        case .safe: node?.safety == .safe
        case .caution: node?.safety == .caution
        case .protected: node?.safety == .protected
        case .artifact: row?.category == "artifact" || node?.category == .buildArtifact
        case .cache: row?.category == "cache" || node?.category == .packageCache || node?.category == .aiCache
        case .packages: row?.category == "dependency" || node?.category == .package
        case .git: row?.worktreeRoot != nil || node?.category == .gitObject || node?.category == .gitWorktree
        case .selected: selected.contains(resourceID)
        case .preserved: preserved.contains(resourceID)
        }
    }
}

extension DiskProjection.Item {
    var selectable: Bool { path != nil && !node.isSymlink }
}

extension WorkspaceData {
    /// Resolve IDs against the active observation. A synthetic remainder and a
    /// missing item, link or changed file type cannot be used as a target.
    /// IDs identify paths. Contents can change between observations.
    private func targets(_ ids: Set<String>) throws -> [String] {
        guard let space, let folder = source.folder, folder.path == space.root.path else { throw LocalScope.Failure.boundary }
        try source.checkScope()
        return try ids.map { id in
            guard let item = space.disk[id], item.selectable, let path = item.path else { throw LocalScope.Failure.boundary }
            if source.example == nil {
                try source.options.scope.checkTarget(path, under: folder, isDirectory: item.node.isDirectory)
            }
            return path
        }.sorted()
    }

    func estimate(ids: Set<String>) throws -> EstimateProjection {
        let paths = try targets(ids)
        return EstimateProjection(try ReclaimEstimator(volumeCollector: source.volumes).report(paths: paths))
    }

    func preview(protectedIDs: Set<String>) throws -> PlanProjection {
        if source.example != nil { return try source.preview() }
        return try source.preview(protected: targets(protectedIDs))
    }
}
