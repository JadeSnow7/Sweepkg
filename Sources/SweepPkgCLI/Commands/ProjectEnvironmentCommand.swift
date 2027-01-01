import ArgumentParser
import SweepPkgCore

struct ProjectDoctorCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "doctor", abstract: "Check declared project runtimes against this invocation's command selection.", discussion: "Reads bounded project declarations and PATH candidate metadata only. Never executes interpreters, scripts, manifests, or toolchain managers. Versions remain unknown unless local project evidence verifies them.")
    @Argument(help: "Starting directory.", completion: .directory) var path = "."
    @Option(help: "Explicit boundary for ancestor discovery.", completion: .directory) var root: String?
    @Flag(help: "Omit detail arrays; keep coverage, counts, blockers, gaps and next query.") var summary = false
    @Flag(help: "Return 1 after displaying a partial report.") var strict = false
    @OptionGroup var display: DisplayOptions
    func run() throws {
        try ProjectEnvironmentOutput.run(path: path, root: root, tool: nil, summary: summary, strict: strict, json: display.json)
    }
}

struct ProjectWhyCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "why", abstract: "Explain a command's PATH selection and project declarations.", discussion: "PATH is resolved relative to the calling process directory, including empty entries. Shows broken links and shadowed executable candidates without running them. Shell aliases and dynamic dispatch remain unverified.")
    @Argument(help: "Starting directory.", completion: .directory) var path = "."
    @Option(help: "Single command name to explain.") var tool: String
    @Option(help: "Explicit boundary for ancestor discovery.", completion: .directory) var root: String?
    @Flag(help: "Omit detail arrays; keep coverage, counts, blockers, gaps and next query.") var summary = false
    @Flag(help: "Return 1 after displaying a partial report.") var strict = false
    @OptionGroup var display: DisplayOptions
    func run() throws {
        try ProjectEnvironmentOutput.run(path: path, root: root, tool: tool, summary: summary, strict: strict, json: display.json)
    }
}

private enum ProjectEnvironmentOutput {
    static func run(path: String, root: String?, tool: String?, summary: Bool, strict: Bool, json: Bool) throws {
        let document: ProjectEnvironmentDocument
        do { document = try ProjectEnvironmentInspector().inspect(path: path, root: root, tool: tool) }
        catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
        catch let error as ProjectEnvironmentError { throw ValidationError(error.localizedDescription) }
        if json { try CLIOutput.json(summary ? document.summarized() : document) }
        else {
            var lines = ["Project readiness \(document.summary.readiness) · \(document.coverage)", "Scope \(document.scope.path)",
                         "Issues \(document.summary.issueCount), blockers \(document.summary.blockerCount), gaps \(document.summary.gapCount)",
                         "Blockers \(document.blockerCodes.joined(separator: ", "))"]
            if !summary {
                for tool in document.tools ?? [] {
                    lines.append("Command \(tool.name) · selected \(tool.selectedPath ?? "unknown") · version \(tool.version ?? "unknown")")
                    lines += tool.searchPath.map { "  Search \($0)" }
                    lines += tool.candidates.map { "  \($0.status) \($0.path)" + ($0.linkTarget.map { " → " + $0 } ?? "") + ($0.installationSource.map { " · " + $0 } ?? "") }
                }
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.basis) \($0.source)" + ($0.value.map { " · " + $0 } ?? "") }
                lines += (document.findings ?? []).map { "\($0.severity) \($0.code) \($0.subject) · \($0.message)" + ($0.suggestedAction.map { " · " + $0 } ?? "") }
            }
            lines += document.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query " + document.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || (strict && document.coverage == "partial") { throw ExitCode.failure }
    }
}
