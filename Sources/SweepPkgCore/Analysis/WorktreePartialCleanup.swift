import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct WorktreePartialCleanup {
    let analyzer: ArtifactsAnalyzer
    let processChecker: ProcessActivityChecker
    let threshold: Int
    let minBytes: Int64
    let now: Date

    func options(for trees: [WorktreeRecord], warnings: inout [String]) -> [String: [ReclaimPartialOption]] {
        var candidates = [String: [ReclaimPartialOption]]()
        var seen = Set<String>()
        for tree in trees where !tree.isSymlink && fileInfo(tree.path).map({ $0.st_mode & S_IFMT }) == S_IFDIR {
            let report = analyzer.analyze(roots: [tree.path], staleDaysThreshold: threshold,
                                          minBytes: minBytes, onlyReclaimable: false, now: now)
            warnings += report.warnings
            let nested = trees.filter { $0.path != tree.path && containsPath(tree.path, $0.path) }
            for artifact in report.artifacts where artifact.path != tree.path {
                // The innermost worktree owns the option, even when both scans reach it.
                guard !nested.contains(where: { containsPath($0.path, artifact.path) }) else { continue }
                let options: [ReclaimPartialOption]
                if artifact.safety == .protected {
                    options = siblings(in: artifact, warnings: &warnings)
                } else if artifact.isScanComplete == true {
                    options = [.init(id: "partial_artifact:" + artifact.path,
                                     title: artifact.displayName + " · " + artifact.projectName,
                                     category: artifact.category, safety: artifact.safety, sizeBytes: artifact.sizeBytes,
                                     path: artifact.path, staleDays: artifact.staleDays, reasons: artifact.reasons,
                                     preservedPaths: nil, suggestedCommand: artifact.suggestedCommand)]
                } else { continue }
                for option in options where option.sizeBytes > 0 && option.sizeBytes >= minBytes {
                    guard !nested.contains(where: { containsPath(option.path, $0.path) || containsPath($0.path, option.path) }),
                          seen.insert(option.path).inserted else { continue }
                    candidates[tree.path, default: []].append(option)
                }
            }
        }
        let activity = processChecker.check(seen.sorted())
        return candidates.mapValues { options in
            options.map { option -> ReclaimPartialOption in
                guard let reason = ProcessActivityChecker.reason(activity[option.path]) else { return option }
                return .init(id: option.id, title: option.title, category: option.category, safety: .caution,
                             sizeBytes: option.sizeBytes, path: option.path, staleDays: option.staleDays,
                             reasons: option.reasons + [reason], preservedPaths: option.preservedPaths, suggestedCommand: nil)
            }.sorted {
                if $0.safety != $1.safety { return $0.safety.priority < $1.safety.priority }
                return $0.sizeBytes == $1.sizeBytes ? $0.path < $1.path : $0.sizeBytes > $1.sizeBytes
            }
        }
    }

    private func siblings(in artifact: ArtifactRecord, warnings: inout [String]) -> [ReclaimPartialOption] {
        let root = artifact.path
        let markers: Set<String>
        do {
            markers = try ArtifactCatalog.parentMarkers(for: root)
        } catch {
            warnings.append("Cannot inspect project for: " + root)
            return []
        }
        guard let (rule, marker) = ArtifactCatalog.match(name: (root as NSString).lastPathComponent,
                                                        path: root, markers: markers), rule.kind == artifact.kind else { return [] }
        var clean = [(path: String, size: Int64, days: Int)]()
        var preserved = [String]()
        func visit(_ directory: String, depth: Int) {
            let names: [String]
            do {
                names = try directoryNames(at: directory)
            } catch {
                warnings.append("Cannot read directory: " + directory)
                preserved.append(directory)
                return
            }
            // A checkout is a unit. Never offer its source directories beside its own .git.
            if names.contains(".git") {
                preserved.append(directory)
                return
            }
            for name in names {
                let path = directory + "/" + name
                guard let info = fileInfo(path) else {
                    warnings.append("Cannot inspect: " + path)
                    preserved.append(path)
                    continue
                }
                let relative = String(path.dropFirst(root.count + 1))
                if ContentProtectionScanner.classify(relative, rootName: (root as NSString).lastPathComponent, info: info) != nil {
                    preserved.append(path)
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFDIR else { continue }
                // Finding samples are capped. Check every sibling independently before suggesting it.
                let scan = ContentProtectionScanner.scan(at: path, withinArtifact: root)
                if !scan.isComplete {
                    warnings.append("Incomplete measurement: " + path)
                    preserved.append(path)
                } else if scan.totalCount > 0 {
                    if depth < 2 { visit(path, depth: depth + 1) }
                    else { preserved.append(path) }
                } else {
                    let size = scan.footprint.physicalBytes
                    let date = scan.footprint.lastModified ?? modificationDate(info)
                    clean.append((path, size, max(0, Int(now.timeIntervalSince(date) / 86_400))))
                }
            }
        }
        visit(root, depth: 1)
        let kept = preserved.sorted()
        return clean.map { child in
            let assessment = rule.assessment(marker: marker, projectMarkers: markers, days: child.days,
                                             threshold: threshold, complete: true, protectedContent: false)
            return .init(id: "partial_artifact:" + child.path,
                         title: artifact.displayName + " · " + String(child.path.dropFirst(root.count + 1)),
                         category: artifact.category, safety: assessment.grade, sizeBytes: child.size, path: child.path,
                         staleDays: child.days, reasons: assessment.reasons, preservedPaths: kept.isEmpty ? nil : kept,
                         suggestedCommand: assessment.grade == .safe ? "rm -rf " + shellQuote(child.path) : nil)
        }
    }
}
