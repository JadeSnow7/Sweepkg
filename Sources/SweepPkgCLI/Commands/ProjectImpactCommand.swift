import ArgumentParser
import Foundation
import SweepPkgCore

struct ProjectImpactCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "impact", abstract: "Explain a verified local installation's dependents and read-only repair proposals.",
        discussion: "Uses only in-scope .venv and node_modules static metadata or an explicitly supplied local snapshot. Does not execute providers, interpreters, project scripts or actions. Process use is observed only for explicit --pid values. Scope outside ROOT remains unknown; no safe-removal claim is made.")
    @Argument(help: "Project directory.", completion: .directory) var path = "."
    @Option(help: "Original installation instance ID.") var instance: String
    @Option(help: "Explicit directory boundary.", completion: .directory) var root: String?
    @Option(help: "Existing local snapshot to verify against static metadata.", completion: .file()) var snapshot: String?
    @Option(help: "Existing migration manifest; only in-scope environment paths are compared.", completion: .file()) var manifest: String?
    @Option(name: .long, help: "Observe only this positive PID; repeat for multiple processes.") var pid: [Int32] = []
    @Flag(help: "Omit detail arrays and retain coverage, counts, blockers and the full query.") var summary = false
    @Flag(help: "Return 1 after outputting a partial report.") var strict = false
    @OptionGroup var display: DisplayOptions
    mutating func validate() throws {
        guard !instance.isEmpty, instance.utf8.count <= 4096, instance.rangeOfCharacter(from: .controlCharacters) == nil,
              pid.allSatisfy({ $0 > 0 }) else { throw ValidationError("Use an installation instance ID and positive --pid values.") }
    }
    func run() async throws {
        let report: ProjectImpactDocument
        do { report = try await ProjectImpactInspector().inspect(path: path, root: root, instanceId: instance, snapshot: snapshot, manifest: manifest, pids: pid) }
        catch is ProjectInspectionError { throw ValidationError("The project path must be inside the explicit directory root.") }
        if display.json { try CLIOutput.json(summary ? report.summarized() : report) }
        else {
            var lines = ["Impact · \(report.coverage)", "Scope \(report.scope.root) · target \(report.scope.target) · processes \(report.scope.processVisibility)",
                "Dependents \(report.summary.dependentCount), projects \(report.summary.affectedProjectCount), observed processes \(report.summary.processCount)",
                "Issues \(report.summary.issueCount), blockers \(report.summary.blockerCount), gaps \(report.summary.gapCount)",
                "Requirements: missing \(report.summary.missingCount), version mismatch \(report.summary.versionMismatchCount), target unknown \(report.summary.targetUnknownCount), uncovered \(report.summary.uncoveredCount)"]
            if !summary {
                lines += (report.affectedProjects ?? []).map { "Project \($0.root) · \($0.dependencyPath.joined(separator: " → "))" }
                lines += (report.dependents ?? []).map { "\($0.direct ? "Direct" : "Transitive") dependent \($0.name) · \($0.environmentId) · \($0.dependencyPath.joined(separator: " → "))" }
                lines += (report.requirements ?? []).map { "Requirement \($0.project) · \($0.name)==\($0.version) · \($0.status)" }
                lines += (report.processes ?? []).map { "Process \($0.pid) · started \($0.startedAt) · verified package path reference" }
                lines += (report.previews ?? []).map { "Preview \($0.action) \($0.object) · target \($0.target) · \($0.status) · \($0.reason)\n  Parameters \($0.parameters.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; "))\n  Arguments \($0.arguments?.description ?? "unavailable")\n  Impact \($0.impacts.joined(separator: ", "))\n  Protection \($0.protections.joined(separator: "; "))\n  Benefit \($0.expectedBenefit)\n  Recovery \($0.recovery)\n  Verify \($0.verification.joined(separator: "; "))" }
                lines += (report.evidence ?? []).map { "Evidence \($0.id) \($0.source)" }
            }
            lines += report.blockerCodes.map { "Blocker \($0)" }
            lines += report.gaps.map { "Gap \($0.code) \($0.subject) · \($0.reason)" }
            lines.append("Next query " + report.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if report.coverage == "unavailable" || (strict && report.coverage == "partial") { throw ExitCode.failure }
    }
}
