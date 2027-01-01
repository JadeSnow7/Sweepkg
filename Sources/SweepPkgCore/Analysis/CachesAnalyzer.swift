import Foundation

public struct CachesAnalyzer: Sendable {
    let homeDirectory: String
    let platform: CachePlatform
    let processChecker: ProcessActivityChecker
    let pnpmVersion: @Sendable () -> Int?

    public init(homeDirectory: String = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory(),
                platform: CachePlatform = .current, processChecker: ProcessActivityChecker = .system,
                pnpmVersion: (@Sendable () -> Int?)? = nil) {
        self.homeDirectory = homeDirectory
        self.platform = platform
        self.processChecker = processChecker
        self.pnpmVersion = pnpmVersion ?? CacheCatalog.systemPnpmVersion
    }

    public func analyze(categoryFilter: CacheFilter = .all, includeMissing: Bool = false, now: Date = Date()) -> CachesDocument {
        let catalog = CacheCatalog(homeDirectory: homeDirectory, platform: platform)
        var entries = [CacheEntry]()
        var warnings = Set<String>()
        var seen = Set<FileIdentity>()
        var groups = [DiskCategory: CacheCategorySummary]()
        let selected = catalog.resolvedRules(pnpmVersion: pnpmVersion, warnings: &warnings) { category, _ in
            categoryFilter == .all || categoryFilter.rawValue == category.rawValue
        }
        let activity = processChecker.check(selected.map(\.path))
        var measurements = [(entry: CacheEntry, footprint: DiskFootprint)]()
        for rule in selected {
            let exists = catalog.isDirectory(rule.path, warnings: &warnings)
            var footprint = DiskFootprint()
            var protection: ContentProtectionScanner?
            if exists {
                if case .gradleTemp = rule.policy {
                    let scan = ContentProtectionScanner.scan(at: rule.path)
                    protection = scan
                    footprint = scan.footprint
                    footprint.estimated = !scan.isComplete
                } else {
                    footprint.walk(rule.path)
                }
            }
            if footprint.estimated { warnings.insert("Incomplete measurement: " + rule.path) }
            let size = footprint.physicalBytes
            guard includeMissing || size > 0 else { continue }
            let processes = activity[rule.path]
            let (safety, reasons) = rule.assessment(processes: processes, complete: !footprint.estimated, protection: protection)
            let entry = CacheEntry(id: rule.path, name: rule.name, ecosystem: rule.ecosystem, category: rule.category,
                                   path: rule.path, exists: exists, sizeBytes: size, fileCount: footprint.fileCount,
                                   lastModifiedAt: footprint.lastModified.map(SweepPkgJSON.timestamp), safety: safety,
                                   reasons: reasons, suggestedCommand: safety == .safe ? rule.suggestedCommand : nil,
                                   activeProcessCount: processes?.count, activeProcesses: processes)
            measurements.append((entry, footprint))
        }
        // A hardlink shared with a caution entry belongs to it, including late scan downgrades.
        measurements.sort {
            let lhs = $0.entry, rhs = $1.entry
            return lhs.safety == rhs.safety ? lhs.path > rhs.path : lhs.safety.priority < rhs.safety.priority
        }
        while let (entry, footprint) = measurements.popLast() {
            entries.append(entry)
            let unique = footprint.files.reduce(Int64(0)) { total, file in
                total + (seen.insert(file.key).inserted ? file.value : 0)
            }
            var group = groups[entry.category] ?? .init(category: entry.category)
            group.count += 1
            group.totalBytes += unique
            if entry.safety == .safe { group.safeBytes += unique } else { group.cautionBytes += unique }
            groups[entry.category] = group
        }
        entries.sort {
            if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
            return $0.sizeBytes == $1.sizeBytes ? $0.path < $1.path : $0.sizeBytes > $1.sizeBytes
        }
        let safe = entries.filter { $0.safety == .safe }.count
        let categories = groups.values.sorted { $0.category.rawValue < $1.category.rawValue }
        let safeBytes = categories.reduce(0) { $0 + $1.safeBytes }
        let cautionBytes = categories.reduce(0) { $0 + $1.cautionBytes }
        return .init(generatedAt: SweepPkgJSON.timestamp(now), categoryFilter: categoryFilter,
                     summary: .init(entryCount: entries.count, totalBytes: safeBytes + cautionBytes, safeCount: safe,
                                    safeBytes: safeBytes, cautionCount: entries.count - safe, cautionBytes: cautionBytes),
                     byCategory: categories, entries: entries, warnings: warnings.sorted())
    }
}
