import ArgumentParser
import SweepPkgCore

struct ReclaimPlanCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "plan", abstract: "Preview a protected, target-volume reclaim plan without executing or approving changes.",
        discussion: "Only explicit roots are scanned. Source, worktrees with unverified Git state, sessions, models, persistent data, protected content and unknown activity are excluded. --pid restricts activity visibility to the specified processes; an absent match is only meaningful within that scope. Joint P2 estimates preserve hard links, clone uncertainty and per-volume boundaries. Create a checkpoint with all selected paths and protections before any separately approved change, then verify --strict --wait 15 --wait 30.")
    @OptionGroup var options: ReclaimPlanOptions
    @Flag(help: "Omit detail arrays; retain scope, estimates, gaps, counts and the reproducible query.") var summary = false
    @Flag(help: "Return 1 after displaying a partial report.") var strict = false
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let document = try options.report().document
        if display.json { try CLIOutput.json(summary ? document.summarized() : document) }
        else {
            var lines = ["Read-only reclaim plan · \(document.coverage)", "Target \(document.scope.volumePath) · goal \(options.goalBytes) bytes", "Activity visibility \(document.scope.visibility); this preview grants no execution approval."]
            lines.append("Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount), candidates \(document.summary.candidateCount)")
            lines.append("Blocking codes " + (document.blockerCodes.isEmpty ? "none" : document.blockerCodes.joined(separator: ", ")))
            lines.append("Protection " + (document.scope.protect.isEmpty ? "none explicitly requested" : document.scope.protect.joined(separator: ", ")))
            lines.append("Validation: checkpoint all selected --path and --protect values before any separately approved change; verify --strict --wait 15 --wait 30. Stop expanding removal on protection changes or new broken links.")
            for plan in document.plans {
                lines.append("\(plan.id) · \(plan.goalStatus) · selected \(plan.selectedCount), excluded \(plan.excludedCount)")
                if let bytes = plan.spaceAccounting.estimatedImmediateReclaimBytes { lines.append("Estimated immediate reclaim \(bytes) bytes") }
                if let shortfall = plan.shortfallBytes { lines.append("Shortfall \(shortfall) bytes") }
                if !summary {
                    lines += (plan.selected ?? []).map { "Select \($0.path) · \($0.rebuildCost) · exact-directory preview" }
                    lines += (plan.excluded ?? []).map { "Exclude \($0.path) · " + $0.reasonCodes.joined(separator: ", ") + " · " + $0.reasons.joined(separator: " ") }
                }
                lines += plan.reasons
            }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query " + document.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || strict && document.coverage == "partial" { throw ExitCode.failure }
    }
}

struct ReclaimPlanOptions: ParsableArguments {
    @Option(help: "Explicit scan boundary (required, repeatable).", completion: .directory) var root: [String] = []
    @Option(help: "Existing path identifying the target volume.", completion: .directory) var volume: String
    @Option(name: .customLong("goal-bytes"), parsing: .unconditional, help: "Desired positive increase in available bytes.") var goalBytes: Int64
    @Option(help: "Protect this target, descendants, aliases and containing removal actions (repeatable).") var protect: [String] = []
    @Option(name: .customLong("preserve-recent-days"), parsing: .unconditional, help: "Preserve recent verified file/project activity; unknown history is retained.") var preserveRecentDays: Int?
    @Flag(help: "Read scoped metadata and volume counters only. Unknown process activity excludes affected candidates.") var localMetadata = false
    @Option(parsing: .unconditionalSingleValue, help: "Limit process visibility to this PID (repeatable).") var pid: [Int32] = []

    func validate() throws {
        if localMetadata && !pid.isEmpty { throw ValidationError("--local-metadata cannot be combined with --pid.") }
        guard !root.isEmpty, (root + [volume] + protect).allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }), goalBytes > 0,
              preserveRecentDays.map({ $0 >= 0 }) != false, pid.allSatisfy({ $0 > 0 }) else {
            throw ValidationError("Provide nonempty --root and --volume paths, positive --goal-bytes and --pid, and nonnegative --preserve-recent-days.")
        }
    }

    func report() throws -> ResourceReport<ReclaimPlanDocument> {
        do {
            let planner = localMetadata ? ReclaimPlanner.localMetadata : ReclaimPlanner()
            return try planner.preview(roots: root, volume: volume, goalBytes: goalBytes, protect: protect,
                preserveRecentDays: preserveRecentDays, pids: pid.isEmpty ? nil : pid)
        } catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
    }
}
