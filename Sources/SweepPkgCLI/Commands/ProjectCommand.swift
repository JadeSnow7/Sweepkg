import ArgumentParser
import SweepPkgCore

struct ProjectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "project", abstract: "Inspect projects within an explicit directory boundary.",
                                                     subcommands: [ProjectInspectCommand.self, ProjectListCommand.self, ProjectDoctorCommand.self, ProjectWhyCommand.self, ProjectImpactCommand.self, ProjectSizeCommand.self])
}

struct ProjectListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "Discover projects only within an explicit root.",
        discussion: "Skips dependency directories, Git internals, directory links, and other filesystems. Repository links are checked only when all required metadata stays inside ROOT. Static scans never execute project configuration.")

    @Option(help: "Required directory boundary for recursive discovery.", completion: .directory) var root: String
    @Flag(help: "Omit detailed arrays and retain coverage, counts, and the next query.") var summary = false
    @Flag(help: "Return 1 after displaying a partially collected report.") var strict = false
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let document: ProjectListingDocument
        do { document = try ProjectInspector().list(root: root) }
        catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
        if display.json {
            try CLIOutput.json(summary ? document.summarized() : document)
        } else {
            var lines = ["\(document.summary.projectCount) projects · \(document.coverage)", "Scope \(document.scope.root)",
                         "Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount)"]
            if !summary {
                for project in document.projects ?? [] {
                    lines.append("\(project.root) · \(project.ecosystems.joined(separator: ", "))")
                    if let repository = project.repositoryRoot { lines.append("  Repository \(repository)") }
                    if let worktree = project.worktreeRoot { lines.append("  Worktree \(worktree)") }
                    if let workspace = project.workspaceRoot { lines.append("  Workspace \(workspace)") }
                }
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.source)" }
                lines += (document.findings ?? []).map { "Finding \($0.severity) \($0.code) \($0.subject) · \($0.message)" }
            }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query \(document.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))")
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || (strict && document.coverage == "partial") { throw ExitCode.failure }
    }
}

struct ProjectInspectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "inspect", abstract: "Identify the nearest project without executing its configuration.",
        discussion: "The default boundary is PATH itself. Use --root to allow searching its ancestors up to ROOT. Supported markers identify Node, Python, Swift, and Rust projects. Optional --include environment, --include activity, and --include space reuse static runtime checks, one process snapshot, and space accounting. By default none are collected. Activity sees all visible processes unless --pid is given; project association stays within the selected project. No scripts or project tools are executed.")

    @Argument(help: "Starting directory.", completion: .directory) var path = "."
    @Option(help: "Explicit boundary for ancestor discovery.", completion: .directory) var root: String?
    enum Section: String, ExpressibleByArgument, CaseIterable {
        case environment, activity, space
    }
    @Option(name: .customLong("include"), help: "Optional section: environment, activity, or space. Repeat to select more; duplicates collect once.") var includes: [Section] = []
    @Option(name: .long, help: "Positive process ID; repeat to limit activity visibility. Requires --include activity.") var pid: [Int32] = []
    @Flag(help: "Omit detailed arrays and keep coverage, counts, and the next query.") var summary = false
    @Flag(help: "Return 1 after displaying a partially collected report.") var strict = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        guard pid.allSatisfy({ $0 > 0 }), pid.isEmpty || includes.contains(.activity) else {
            throw ValidationError("--pid must be positive and requires --include activity.")
        }
    }

    func run() async throws {
        if !includes.isEmpty {
            let overview: ProjectOverviewDocument
            do {
                overview = try await ProjectOverviewInspector().inspect(path: path, root: root,
                    include: includes.map { ProjectOverviewSection(rawValue: $0.rawValue)! }, pids: pid.isEmpty ? nil : pid)
            } catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
            try outputOverview(overview)
            return
        }
        let document: ProjectInspectionDocument
        do { document = try ProjectInspector().inspect(path: path, root: root) }
        catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
        if display.json {
            try CLIOutput.json(summary ? document.summarized() : document)
        } else {
            let project = document.projects?.first
            var lines = ["Project \(document.projectState) · \(document.coverage) · readiness \(document.summary.readiness)",
                         "Scope \(document.scope.path)",
                         "Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount)"]
            if let project {
                lines.append("Root \(project.root)")
                lines.append("Ecosystems \(project.ecosystems.joined(separator: ", "))")
            }
            if !summary {
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.source)" }
                lines += (document.findings ?? []).map { "\($0.code) \($0.message)" }
            }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query \(document.nextQuery.map(Self.quote).joined(separator: " "))")
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || (strict && document.coverage == "partial") { throw ExitCode.failure }
    }

    private func outputOverview(_ overview: ProjectOverviewDocument) throws {
        let report = summary ? overview.summarized() : overview
        let document = report.inspection
        if display.json { try CLIOutput.json(report) }
        else {
            var lines = ["Project \(document.projectState) · \(document.coverage) · readiness \(document.summary.readiness)",
                "Scope \(document.scope.path) · boundary \(document.scope.root)",
                "Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount)",
                "Blockers \(document.blockerCodes.isEmpty ? "none" : document.blockerCodes.joined(separator: ", "))"]
            if let environment = report.sections.environment {
                lines += ["Section environment · \(environment.coverage) · readiness \(environment.summary.readiness) · observed \(environment.generatedAt)",
                    "  Scope \(environment.scope.path) · boundary \(environment.scope.root)",
                    "  Issues \(environment.summary.issueCount), blockers \(environment.summary.blockerCount), gaps \(environment.summary.gapCount)",
                    "  Blockers \(environment.blockerCodes.isEmpty ? "none" : environment.blockerCodes.joined(separator: ", "))",
                    "  Next query " + environment.nextQuery.map(Self.quote).joined(separator: " ")]
            }
            if let activity = report.sections.activity {
                lines += ["Section activity · \(activity.coverage) · observed \(activity.generatedAt)",
                    "  Scope \(activity.scope.root ?? "unknown") · visibility \(activity.scope.visibility) · PIDs \((activity.scope.pids ?? []).map(String.init).joined(separator: ", "))"]
                if activity.coverage == "unavailable" {
                    lines.append("  Activity observations unavailable.")
                } else {
                    lines.append("  Processes \(activity.summary.processCount), bindings \(activity.summary.bindingCount), exclusive \(activity.summary.exclusiveCount), shared \(activity.summary.sharedCount), unattributed \(activity.summary.unattributedCount)")
                }
                lines += ["  Issues \(activity.summary.issueCount), blockers \(activity.summary.blockerCount), gaps \(activity.summary.gapCount)",
                    "  Blockers \(activity.blockerCodes.isEmpty ? "none" : activity.blockerCodes.joined(separator: ", "))",
                    "  Next query " + activity.nextQuery.map(Self.quote).joined(separator: " ")]
            }
            if let space = report.sections.space {
                let accounting = space.spaceAccounting
                lines += ["Section space · \(space.coverage) · observed \(space.generatedAt)",
                    "  Scope \(space.scope.root) · scan \(space.scanRoot)"]
                if space.coverage == "unavailable" {
                    lines.append("  Space measurement unavailable.")
                } else {
                    lines += ["  Footprint \(accounting.footprintBytes) bytes · by path \(accounting.pathBytes) bytes · measurement \(accounting.measurementComplete ? "stable" : "incomplete")",
                        "  Projects \(space.summary.projectCount), files \(space.summary.fileCount), entries \(space.summary.directoryEntryCount)"]
                    if let own = accounting.privateBytes {
                        lines.append("  Private \(own), retained \(accounting.retainedSharedBytes!), conditional shared \(accounting.reclaimableSharedBytes!), unresolved \(accounting.unresolvedBytes!) bytes")
                    }
                }
                lines += ["  Issues \(space.summary.issueCount), blockers \(space.summary.blockerCount), gaps \(space.summary.gapCount)",
                    "  Blockers \(space.blockerCodes.isEmpty ? "none" : space.blockerCodes.joined(separator: ", "))"]
                lines += accounting.confidenceReasons.map { "  Unresolved \($0)" }
                lines.append("  Next query " + space.nextQuery.map(Self.quote).joined(separator: " "))
            }
            if !summary {
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.basis) \($0.source) · \($0.value ?? "")" }
                lines += (document.findings ?? []).map { "\($0.severity) \($0.code) \($0.subject) · \($0.message)" }
                for process in report.sections.activity?.processes ?? [] {
                    lines.append("PID \(process.pid) started \(process.startedAt) · \(process.ownership) · RSS \(process.rssBytes.map(String.init) ?? "unknown") bytes")
                    lines.append("  Stop risk: \(process.stopRisk) Automatic stop is not authorized.")
                }
                lines += (report.sections.activity?.bindings ?? []).map { "\($0.protocol) \($0.address):\($0.port) · PID \($0.pid)" }
            }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query " + document.nextQuery.map(Self.quote).joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || strict && document.coverage == "partial" { throw ExitCode.failure }
    }

    private static func quote(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}
