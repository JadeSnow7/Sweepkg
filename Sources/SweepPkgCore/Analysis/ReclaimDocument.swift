import Foundation

public enum ReclaimSource: String, Codable, Sendable {
    case packageOrphan = "package_orphan"
    case worktree, artifact, cache
}

public struct ReclaimPartialOption: Encodable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let category: DiskCategory
    public let safety: SafetyGrade
    public let sizeBytes: Int64
    public let path: String
    public let staleDays: Int?
    public let reasons: [String]
    public let preservedPaths: [String]?
    public let suggestedCommand: String?
}

public struct ReclaimItem: Encodable, Sendable {
    public let id: String
    public let title: String
    public let source: ReclaimSource
    public let category: DiskCategory
    public let safety: SafetyGrade
    public let sizeBytes: Int64
    public let path: String?
    public let staleDays: Int?
    public let reasons: [String]
    public let suggestedCommand: String?
    public let partialOptions: [ReclaimPartialOption]?

    init(id: String, title: String, source: ReclaimSource, category: DiskCategory, safety: SafetyGrade,
         sizeBytes: Int64, path: String?, staleDays: Int?, reasons: [String], suggestedCommand: String?,
         partialOptions: [ReclaimPartialOption]? = nil) {
        self.id = id
        self.title = title
        self.source = source
        self.category = category
        self.safety = safety
        self.sizeBytes = sizeBytes
        self.path = path
        self.staleDays = staleDays
        self.reasons = reasons
        self.suggestedCommand = suggestedCommand
        self.partialOptions = partialOptions?.isEmpty == true ? nil : partialOptions
    }
}

public struct ReclaimSummary: Encodable, Equatable, Sendable {
    public let itemCount: Int
    public let totalBytes: Int64
    public let safeCount: Int
    public let safeBytes: Int64
    public let cautionCount: Int
    public let cautionBytes: Int64
    public let protectedCount: Int?
    public let protectedBytes: Int64?
    public let partialSafeCount: Int?
    public let partialSafeBytes: Int64?

    init(_ items: [ReclaimItem], attributedBytes: [String: Int64]? = nil) {
        func bytes(_ item: ReclaimItem) -> Int64 {
            if let attributedBytes { return attributedBytes[item.id]! }
            return item.sizeBytes
        }
        itemCount = items.count
        totalBytes = items.reduce(0) { $0 + bytes($1) }
        let safe = items.filter { $0.safety == .safe }
        safeCount = safe.count
        safeBytes = safe.reduce(0) { $0 + bytes($1) }
        let caution = items.filter { $0.safety == .caution }
        cautionCount = caution.count
        cautionBytes = caution.reduce(0) { $0 + bytes($1) }
        let protected = itemCount - safeCount - cautionCount
        let protectedSize = totalBytes - safeBytes - cautionBytes
        protectedCount = protected == 0 ? nil : protected
        protectedBytes = protectedSize == 0 ? nil : protectedSize

        // Partial alternatives already occupy space in the parent worktree's footprint.
        let partial = items.filter { $0.source == .worktree && $0.safety != .safe }
            .flatMap { $0.partialOptions ?? [] }.filter { $0.safety == .safe }
        let partialSize = partial.reduce(0) { $0 + $1.sizeBytes }
        partialSafeCount = partial.isEmpty ? nil : partial.count
        partialSafeBytes = partialSize == 0 ? nil : partialSize
    }
}

public struct ReclaimSourceSummary: Encodable, Equatable, Sendable {
    public let source: ReclaimSource
    public let count: Int
    public let totalBytes: Int64
    public let safeBytes: Int64
    public let cautionBytes: Int64
}

public struct ReclaimCategorySummary: Encodable, Equatable, Sendable {
    public let category: DiskCategory
    public let count: Int
    public let totalBytes: Int64
    public let safeBytes: Int64
    public let cautionBytes: Int64
}

public struct ReclaimDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "reclaim"
    public let generatedAt: String
    public let tool = ToolInfo()
    public let scannedRoots: [String]
    public let staleDaysThreshold: Int
    public let minBytes: Int64
    public let summary: ReclaimSummary
    public let spaceAccounting: SpaceAccounting
    public let volumeDiagnostics: [VolumeDiagnostic]
    public let bySource: [ReclaimSourceSummary]
    public let byCategory: [ReclaimCategorySummary]
    public let items: [ReclaimItem]
    public let warnings: [String]

    init(now: Date, roots: [String], volumes: VolumeInspection, staleDaysThreshold: Int, minBytes: Int64, items: [ReclaimItem],
         onlySafe: Bool, top: Int, warnings: [String], attributedBytes: [String: Int64]? = nil,
         allocation: SharedSpaceEstimate? = nil, allocationReasons: [String] = [], additionalUnresolvedBytes: Int64 = 0) {
        generatedAt = SweepPkgJSON.timestamp(now)
        scannedRoots = roots
        self.staleDaysThreshold = staleDaysThreshold
        self.minBytes = minBytes
        self.warnings = Set(warnings).sorted()
        summary = ReclaimSummary(items, attributedBytes: attributedBytes)
        volumeDiagnostics = volumes.diagnostics
        spaceAccounting = volumes.accounting(footprintBytes: summary.totalBytes, safeFootprintBytes: summary.safeBytes,
                                            allocation: allocation, allocationReasons: allocationReasons,
                                            additionalUnresolvedBytes: additionalUnresolvedBytes)
        bySource = Dictionary(grouping: items, by: \.source).map { source, members in
            let s = ReclaimSummary(members, attributedBytes: attributedBytes)
            return ReclaimSourceSummary(source: source, count: s.itemCount, totalBytes: s.totalBytes,
                                        safeBytes: s.safeBytes, cautionBytes: s.cautionBytes)
        }.sorted { $0.source.rawValue < $1.source.rawValue }
        byCategory = Dictionary(grouping: items, by: \.category).map { category, members in
            let s = ReclaimSummary(members, attributedBytes: attributedBytes)
            return ReclaimCategorySummary(category: category, count: s.itemCount, totalBytes: s.totalBytes,
                                          safeBytes: s.safeBytes, cautionBytes: s.cautionBytes)
        }.sorted { $0.category.rawValue < $1.category.rawValue }
        let visible = items.filter { !onlySafe || $0.safety == .safe }.sorted {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.id < $1.id : $0.sizeBytes > $1.sizeBytes
        }
        self.items = top == 0 ? visible : Array(visible.prefix(top))
    }
}
