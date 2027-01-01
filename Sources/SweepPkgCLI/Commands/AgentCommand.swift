import ArgumentParser
import Foundation
import SweepPkgCore

struct AgentCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent",
        abstract: "Non-interactive, read-only JSON reports for agents.",
        discussion: """
            Reports use schemaVersion 2. Read one JSON document from stdout and diagnostics from stderr.
            Exit 0 for results (including partial unless --strict), 1 for unavailable data, strict partial,
            integrity failure or runtime failure, 2 for invalid input, 130 for cooperative interruption.
            No command in this group accepts --apply. A report or checkpoint never authorizes a change.

              sweep-pkg agent capabilities
              sweep-pkg agent scan --root . --strict
              sweep-pkg agent disk --root . --max-depth 2
              sweep-pkg agent graph --provider npm --current-env-only --no-size
              sweep-pkg agent plan --root . --volume . --goal-bytes 1048576 --pid "$PID"
            """,
        subcommands: [Capabilities.self, Scan.self, Disk.self, Graph.self, Estimate.self, Plan.self, Verify.self]
    )

    func run() throws { throw ValidationError("Choose an agent command. Start with 'sweep-pkg agent capabilities'.") }

    struct Capabilities: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Describe the local agent contract without scanning.")
        @Flag(help: "Accepted for consistency. JSON is always enabled.") var json = false

        func run() throws {
            struct LocalMetadata: Encodable {
                let flag = "--local-metadata"
                let commands = ["disk", "estimate", "graph", "plan"]
                let graphProviders = LocalPackageInventory.providers
                let graphSkipSizeFlag = "--no-size"
                let launchesPackageManagers = false
                let inspectsRunningProcesses = false
            }
            struct Contract: Encodable {
                let schemaVersion = SweepPkgSchema.currentVersion
                let kind = "agent_capabilities"
                let tool = ToolInfo()
                let interactive = false
                let localMetadata = LocalMetadata()
                let executionAllowed = false
                let resultKind = "resource_report"
                let diagnosticKind = "agent_diagnostic"
                let documents = ["scan": "project_size", "disk": "disk", "graph": "graph",
                                 "estimate": "reclaim_estimate", "plan": "reclaim_plan", "verify": "reclaim_verification"]
                let exitCodes = ["result": 0, "failure": 1, "invalid_arguments": 2, "cancelled": 130]
            }
            try CLIOutput.json(Contract())
        }
    }

    struct Scan: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Measure projects and resources under one explicit directory.")
        @Option(help: "Directory boundary for both discovery and measurement.", completion: .directory) var root: String
        @OptionGroup var output: AgentOutput

        func run() throws {
            try output.emit(ProjectSpaceInspector().inventory(root: root))
        }
    }

    struct Disk: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Return a disk tree with physical bytes, categories and risk grades.",
            discussion: "Measure the selected subtree. Parent cache and project evidence outside the root is excluded and reported as a gap.")
        @Option(help: "Explicit file or directory to measure.", completion: .file()) var root: String
        @OptionGroup var options: DiskOptions
        @OptionGroup var output: AgentOutput

        func run() throws {
            try output.emit(options.report(root: root))
        }
    }

    struct Graph: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Return installed package instances, dependency edges and clusters.",
            discussion: "Select --provider explicitly. --local-metadata reads standard Homebrew and npm records without launching tools. Add --no-size to skip recursive measurement. Otherwise local provider tools ignore the saved registry. For npm and pip, choose --current-env-only or pass --env-path with --only-env-path to narrow discovery.")
        @OptionGroup var selection: ProviderOptions
        @Flag(help: "Skip optional package size measurements.") var noSize = false
        @Flag(help: "Accepted for consistency. JSON is always enabled.") var json = false

        func run() async throws {
            if selection.localMetadata {
                guard !selection.provider.isEmpty else { throw ValidationError("Choose at least one provider.") }
                let results = try await selection.scanResults()
                let report = try await PackageGraphAnalyzer().report(results: results, includeSizes: !noSize)
                try AgentOutput.emit(report, strict: selection.strict)
                return
            }
            let options = ScanOptions(includeMultipleEnvironments: !selection.currentEnvOnly,
                                      extraEnvironmentPaths: selection.envPath,
                                      onlyExplicitEnvironments: selection.onlyEnvPath)
            do {
                let report = try await PackageGraphAnalyzer().report(providerIDs: selection.provider,
                                                                     options: options, includeSizes: !noSize)
                try AgentOutput.emit(report, strict: selection.strict)
            } catch let error as PackageGraphRequestError {
                throw ValidationError(error.localizedDescription)
            }
        }
    }

    struct Estimate: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Estimate a joint selection, without performing a change.")
        @Flag(help: "Use volume counters only, without process and snapshot probes.") var localMetadata = false
        @Option(help: "Selected path (required, repeatable).", completion: .file()) var path: [String] = []
        @OptionGroup var output: AgentOutput

        func validate() throws {
            guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty }) else { throw ValidationError("Provide one or more nonempty --path values.") }
        }

        func run() throws {
            try output.emit(ReclaimEstimator(volumeCollector: localMetadata ? .localMetadata : .system).report(paths: path))
        }
    }

    struct Plan: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Preview protected, volume-specific alternatives. This does not execute or authorize cleanup.",
            discussion: "By default, activity evidence covers all visible processes. --local-metadata skips process inspection. Repeat --pid to limit the scope. Estimated bytes are separate from verified volume deltas.")
        @OptionGroup var options: ReclaimPlanOptions
        @OptionGroup var output: AgentOutput

        func run() throws {
            try output.emit(options.report())
        }
    }

    struct Verify: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Compare two checkpoint files offline. Never scan paths from a saved artifact.",
            discussion: "An integrity failure always returns 1 with the verification report. Use 'reclaim checkpoint' separately to capture an explicit selection.")
        @Argument(help: "Earlier checkpoint file.", completion: .file()) var before: String
        @Argument(help: "Later checkpoint file.", completion: .file()) var after: String
        @OptionGroup var output: AgentOutput

        func run() async throws {
            for file in [before, after] {
                guard !file.isEmpty else { throw ValidationError("Provide two nonempty checkpoint file paths.") }
                let attributes = try FileManager.default.attributesOfItem(atPath: file)
                guard attributes[.type] as? FileAttributeType == .typeRegular else {
                    throw ValidationError("Checkpoint inputs must be regular files.")
                }
            }
            let report = try await ReclaimVerifier().compare(before: before, after: after)
            try AgentOutput.emit(report, strict: output.strict, integrityPassed: report.document.integrity.passed)
        }
    }
}
