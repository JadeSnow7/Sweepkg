import ArgumentParser
import SweepPkgCore

struct ProjectSizeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "size", abstract: "Measure project, worktree and resource occupancy inside an explicit boundary.",
        discussion: "Uses the nearest recognized project, or PATH when unrecognized. Traverses in-scope dependencies and artifacts without executing configuration, tools or Git. Does not follow directory links, cross filesystems, or scan HOME and global caches. Preserves hard-link sources, deduplicates by device and inode, and reports scan changes and unresolved allocation. Occupancy is not a promise of freed space.")
    @Argument(help: "Starting directory.", completion: .directory) var path = "."
    @Option(help: "Explicit boundary for ancestor project and worktree discovery.", completion: .directory) var root: String?
    @Flag(help: "Omit detail arrays; retain scope, coverage, gaps, statistics and the full query.") var summary = false
    @Flag(help: "Return 1 after displaying a partial report.") var strict = false
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let document: ProjectSpaceDocument
        do { document = try ProjectSpaceInspector().inspect(path: path, root: root) }
        catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
        if display.json { try CLIOutput.json(summary ? document.summarized() : document) }
        else {
            let accounting = document.spaceAccounting
            var lines = ["Project size · \(document.coverage)", "Scope \(document.scope.root) · scan \(document.scanRoot)",
                "Footprint \(accounting.footprintBytes) bytes · by path \(accounting.pathBytes) bytes · measurement \(accounting.measurementComplete ? "stable" : "incomplete")",
                "Projects \(document.summary.projectCount), files \(document.summary.fileCount), entries \(document.summary.directoryEntryCount)",
                "Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount)"]
            if let own = accounting.privateBytes { lines.append("Private \(own), retained \(accounting.retainedSharedBytes!), conditional shared \(accounting.reclaimableSharedBytes!), unresolved \(accounting.unresolvedBytes!) bytes") }
            if !summary {
                lines += (document.projects ?? []).map { "Project \($0.root) · worktree \($0.worktreeRoot ?? "unknown")" }
                lines += (document.resources ?? []).map { "\($0.category) \($0.source) · \($0.footprintBytes) bytes · project \($0.projectRoot ?? "unclassified")" }
                lines += (document.sharedFiles ?? []).map { "Shared file \($0.device):\($0.inode) · " + $0.sources.map { "\($0.path) [\($0.category)]" }.joined(separator: ", ") }
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.source) · \($0.value ?? "")" }
            }
            lines += accounting.confidenceReasons.map { "Unresolved \($0)" }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query " + document.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || strict && document.coverage == "partial" { throw ExitCode.failure }
    }
}
