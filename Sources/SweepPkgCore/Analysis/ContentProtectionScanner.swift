import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum ProtectedContentKind: String, Codable, Sendable {
    case acceptanceEvidence, mediaArtifact, diskImage, localHandoff, nestedGitRepo
    case unclassifiedIgnored, incompleteScan

    var reason: String {
        switch self {
        case .acceptanceEvidence: "Acceptance evidence or report"
        case .mediaArtifact: "Screenshot, image or recording"
        case .diskImage: "Disk image"
        case .localHandoff: "Non-empty local handoff file"
        case .nestedGitRepo: "Nested Git repository or worktree"
        case .unclassifiedIgnored: "Ignored entry outside known build or cache directories"
        case .incompleteScan: "Could not inspect entry"
        }
    }
}

public struct ProtectedContentFinding: Codable, Sendable, Equatable {
    public let kind: ProtectedContentKind
    public let relativePath: String
    public let reason: String
}

struct ContentProtectionScanner: Sendable {
    private static let swiftBuildOutputs: Set<Substring> = ["Intermediates.noindex", "Products", "XCBuildData"]
    private static let reports: Set<String> = ["json", "md", "txt", "log", "html", "csv"]
    private static let media: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "mov", "mp4", "mkv"]
    private static let images: Set<String> = ["img", "qcow2", "raw", "dmg", "iso", "vmdk", "sparseimage", "sparsebundle"]
    private static let packageAssets = ["icon", "logo", "badge", "favicon", "sprite"]
    private static let keywords = ["evidence", "acceptance", "validation", "report", "handoff", "benchmark"]
    private static let rebuildable = ArtifactCatalog.directories.subtracting([".venv", "venv"])

    private(set) var findings = [ProtectedContentFinding]()
    private(set) var totalCount = 0
    private(set) var isComplete = true
    private(set) var hasProtectedContent = false
    private(set) var footprint = DiskFootprint()
    private(set) var newestEntry: Date?
    private var unclassified = false

    var reasons: [String] {
        var reasons = [String]()
        if hasProtectedContent { reasons.append("Contains protected content") }
        if unclassified { reasons.append(ProtectedContentKind.unclassifiedIgnored.reason) }
        if !isComplete { reasons.append("Content scan incomplete") }
        return reasons
    }

    // Keep the decision independent of both traversal order and the sample limit.
    mutating func record(_ kind: ProtectedContentKind, _ path: String, reason: String? = nil) {
        totalCount += 1
        switch kind {
        case .incompleteScan: isComplete = false
        case .unclassifiedIgnored: unclassified = true
        default: hasProtectedContent = true
        }
        let finding = ProtectedContentFinding(kind: kind, relativePath: path, reason: reason ?? kind.reason)
        let index = findings.firstIndex {
            $0.relativePath == path ? $0.kind.rawValue > kind.rawValue : path.utf8.lexicographicallyPrecedes($0.relativePath.utf8)
        } ?? findings.count
        guard index < 20 else { return }
        findings.insert(finding, at: index)
        if findings.count > 20 { findings.removeLast() }
    }

    static func scan(at path: String, worktree: Bool = false, ignoredPaths: [String]? = [],
                     untrackedPaths: [String] = [], withinArtifact artifact: String? = nil, allowedDevice: dev_t? = nil) -> Self {
        var scan = Self()
        if let ignoredPaths {
            for ignored in ignoredPaths {
                let components = ignored.split(separator: "/")
                let directories = components.dropLast(ignored.hasSuffix("/") ? 0 : 1)
                if !directories.contains(where: { rebuildable.contains(String($0)) }) {
                    scan.record(.unclassifiedIgnored, ignored)
                }
            }
        } else {
            scan.record(.incompleteScan, ".", reason: "Git status failed or was truncated")
        }
        // A subtree of out/ or .local/ must retain the protection rules of its ancestors.
        let root = artifact ?? entryPath(path)
        let gradleTemp = root.hasSuffix("/.gradle/.tmp")
        let start = artifact.map { String(path.dropFirst($0.count + 1)) } ?? ""
        let rootName = root.hasSuffix("/.build/out") ? ".build/out" : (root as NSString).lastPathComponent
        // Git may report a whole ignored directory once, with a trailing slash.
        let localPaths = Set(((ignoredPaths ?? []) + untrackedPaths).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        var pending = [(start, !worktree || ignoredPaths == nil)]
        while let (relative, inspectContent) = pending.popLast() {
            let full = relative.isEmpty ? root : root + "/" + relative
            guard let info = fileInfo(full), allowedDevice == nil || info.st_dev == allowedDevice else {
                scan.record(.incompleteScan, relative.isEmpty ? "." : relative)
                continue
            }
            let type = info.st_mode & S_IFMT
            if worktree && relative == ".git" {
                // Count the linked worktree pointer, but Git metadata never establishes activity.
                if type == S_IFREG { scan.footprint.add(info) }
                continue
            }
            scan.footprint.add(info)
            if !relative.isEmpty || type != S_IFDIR {
                let date = modificationDate(info)
                scan.newestEntry = max(scan.newestEntry ?? date, date)
                let file = relative.isEmpty ? rootName : relative
                if worktree && file.hasSuffix("/.git") {
                    scan.record(.nestedGitRepo, file)
                } else if gradleTemp && type == S_IFREG && file.lowercased().hasSuffix(".log") {
                    scan.record(.acceptanceEvidence, file, reason: "Gradle diagnostic log")
                } else if inspectContent, let kind = classify(file, rootName: rootName, info: info) {
                    scan.record(kind, file)
                }
            }
            guard type == S_IFDIR else { continue }
            do {
                for name in try directoryNames(at: full) {
                    let child = relative.isEmpty ? name : relative + "/" + name
                    pending.append((child, inspectContent || localPaths.contains(child)))
                }
            } catch {
                scan.record(.incompleteScan, relative.isEmpty ? "." : relative, reason: "Cannot read directory")
            }
        }
        return scan
    }

    static func classify(_ relative: String, rootName: String, info: stat) -> ProtectedContentKind? {
        let type = info.st_mode & S_IFMT
        guard type == S_IFREG || type == S_IFDIR else { return nil }
        let parts = relative.split(separator: "/")
        guard let basename = parts.last else { return nil }
        if basename == ".git" { return .nestedGitRepo }
        let name = basename.lowercased()
        if type == S_IFDIR { return name.hasSuffix(".sparsebundle") ? .diskImage : nil }
        let ext = name.lastIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? ""
        if images.contains(ext) { return .diskImage }
        let parents = parts.dropLast()
        let local = rootName == ".local" || parents.contains(".local")
        // Exempt only SwiftBuild's own out component. A nested project out still counts.
        let output = rootName == "out"
            || (rootName == ".build/out" && !swiftBuildOutputs.contains(parents.first ?? ""))
            || parents.indices.contains { index in
                guard parents[index] == "out" else { return false }
                let inBuild = index == 0 ? rootName == ".build" : parents[index - 1] == ".build"
                return !inBuild || index + 1 == parents.endIndex || !swiftBuildOutputs.contains(parents[index + 1])
            }
        if media.contains(ext) {
            // Packages ship icons and badges alongside sources. Still protect captures and recordings.
            let dependency = rootName == "node_modules" ? !parents.isEmpty : parents.dropLast().contains("node_modules")
            if dependency && !local && !output && ["png", "jpg", "jpeg", "webp", "gif"].contains(ext)
                && packageAssets.contains(where: name.contains)
                && !["screen", "capture", "evidence", "acceptance"].contains(where: name.contains) { return nil }
            return .mediaArtifact
        }
        if name == "summary.json" || ((reports.contains(ext) || ["", "jsonl", "xml", "pdf", "zip", "yaml", "yml"].contains(ext))
            && keywords.contains(where: name.contains))
            || (reports.contains(ext) && (output || local)) { return .acceptanceEvidence }
        if local && info.st_size > 0 { return .localHandoff }
        return nil
    }
}
