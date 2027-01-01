import ArgumentParser
import Foundation
import SweepPkgCore

struct ReclaimCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reclaim", abstract: "Report reclaimable space and the evidence for each suggestion.",
        discussion: """
            Run without a subcommand to scan. Use 'sweep-pkg reclaim scan --help' for scan options.

              sweep-pkg reclaim [--root <root> ...] [--no-ai-roots] [--stale-days <days>] [--top <n>]
                                [--min-mb <size>] [--no-packages] [--only-safe] [--no-registry] [--json] [--no-color]
            """,
        subcommands: [ReclaimScanCommand.self, ReclaimPlanCommand.self, ReclaimEstimateCommand.self, ReclaimCheckpointCommand.self, ReclaimVerifyCommand.self],
        defaultSubcommand: ReclaimScanCommand.self
    )
}

struct ReclaimEstimateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "estimate", abstract: "Measure the selected paths and estimate their space recovery without changing anything.")

    @Flag(help: "Use volume counters only, without process and snapshot probes.") var localMetadata = false
    @Option(name: .long, help: "Select a file or directory (repeatable). Final symbolic links are not followed.")
    var path: [String] = []
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        guard !path.isEmpty, path.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw ValidationError("Provide at least one nonempty --path.")
        }
    }

    func run() throws {
        let document = ReclaimEstimator(volumeCollector: localMetadata ? .localMetadata : .system).estimate(paths: path)
        if display.json { try CLIOutput.json(document) }
        else { try CLIOutput.text(TextFormatter.reclaimEstimate(document, style: display.stdout)) }
    }
}

struct ReclaimScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "scan", abstract: "Report reclaimable space and the evidence for each suggestion.")

    @Option(help: "Scan this directory (repeatable). Defaults to registered workspaces or the current directory.", completion: .directory)
    var root: [String] = []
    @Flag(name: .customLong("no-ai-roots"), help: "Skip automatic T3, Codex and Cursor worktree roots.") var noAIRoots = false
    @Option(parsing: .unconditional, help: "Minimum days idle for worktrees and artifacts to be safe.") var staleDays = 14
    @Option(parsing: .unconditional, help: "Maximum items to show (0 shows all).") var top = 20
    @Option(name: .customLong("min-mb"), parsing: .unconditional, help: "Minimum item size in MiB.") var minMB: Int64 = 0
    @Flag(help: "Skip the package manager scan.") var noPackages = false
    @Flag(help: "Show only safe items. Totals include all qualifying items.") var onlySafe = false
    @Flag(help: "Ignore the environment registry.") var noRegistry = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if staleDays < 0 { throw ValidationError("--stale-days must be zero or greater.") }
        if top < 0 { throw ValidationError("--top must be zero or greater.") }
        if !(0...(Int64.max / 1_048_576)).contains(minMB) {
            throw ValidationError("--min-mb must be a nonnegative size representable in bytes.")
        }
    }

    func run() async throws {
        let entries = !noRegistry && (root.isEmpty || !noPackages) ? ScanRegistry.validEntries() : []
        let roots = root.isEmpty ? entries.filter { $0.kind == .workspace }.map(\.path) : root
        let environmentPaths = entries.filter { $0.kind != .workspace }.map(\.path)
        let analyzer = ReclaimAnalyzer(packageScan: {
            let results = await PackageScanner.shared.scanAll(options: ScanOptions(extraEnvironmentPaths: environmentPaths))
            return (results, await DependencyCollector().collect(for: results))
        })
        let document = await analyzer.analyze(roots: roots, includeAIRoots: !noAIRoots,
            staleDaysThreshold: staleDays, top: top, minBytes: minMB * 1_048_576, includePackages: !noPackages, onlySafe: onlySafe)
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.reclaim(document, style: display.stdout))
        }
    }
}

struct VerificationVolumeOptions: ParsableArguments {
    @Flag(help: "Skip process and snapshot probes. This limits volume diagnostics only. Protected files are still hashed and Git branches still queried when requested.")
    var volumeCountersOnly = false

    var verifier: ReclaimVerifier { ReclaimVerifier(volumeCollector: volumeCountersOnly ? .localMetadata : .system) }
}

struct ReclaimCheckpointCommand: AsyncParsableCommand {
    @OptionGroup var volumes: VerificationVolumeOptions
    static let configuration = CommandConfiguration(commandName: "checkpoint", abstract: "Save space measurements and integrity checks without cleaning anything.")

    @Argument(help: "Destination JSON file. Replaces an existing file.", completion: .file(extensions: ["json"]))
    var outputFile: String
    @Option(name: .long, help: "Measure physical space at this path (repeatable).") var path: [String] = []
    @Option(name: .long, help: "Record files, permissions and symlinks here (repeatable).") var protect: [String] = []
    @Option(name: .long, help: "Record local Git branches here (repeatable).") var repo: [String] = []
    @Option(name: .customLong("check-project"), help: "Check this project directory for broken symlinks and recovery commands (repeatable).")
    var checkProject: [String] = []
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        let scope = path + protect + repo + checkProject
        guard !scope.isEmpty, !scope.contains("") else {
            throw ValidationError("Provide at least one nonempty --path, --protect, --repo or --check-project.")
        }
    }

    func run() async throws {
        let document = await volumes.verifier.checkpoint(paths: path, protect: protect, repos: repo, checkProjects: checkProject)
        try ReclaimCheckpointStore.save(document, to: URL(fileURLWithPath: outputFile))
        let summary = ReclaimCheckpointSavedDocument(document, file: outputFile)
        if display.json { try CLIOutput.json(summary) }
        else { try CLIOutput.text(TextFormatter.reclaimCheckpointSaved(summary, style: display.stdout)) }
    }
}

struct ReclaimVerifyCommand: AsyncParsableCommand {
    @OptionGroup var volumes: VerificationVolumeOptions
    static let configuration = CommandConfiguration(commandName: "verify", abstract: "Compare a checkpoint with live measurements or a second file offline.")

    @Argument(help: "Baseline checkpoint.", completion: .file(extensions: ["json"])) var beforeFile: String
    @Argument(help: "Optional later checkpoint for offline comparison.", completion: .file(extensions: ["json"])) var afterFile: String?
    @Option(name: .long, parsing: .unconditionalSingleValue, help: "Wait this many seconds before another live volume sample (repeatable).")
    var wait: [Int] = []
    @Option(name: .customLong("check-project"), help: "Check this project directory for broken symlinks and recovery commands (repeatable).")
    var checkProject: [String] = []
    @Flag(help: "Exit 1 after reporting integrity failures or incomplete scans.") var strict = false
    @OptionGroup var display: DisplayOptions

    func validate() throws {
        if checkProject.contains("") { throw ValidationError("--check-project requires a nonempty directory.") }
        if afterFile != nil && !checkProject.isEmpty { throw ValidationError("--check-project requires live verification. Omit the after-file.") }
        if afterFile != nil && !wait.isEmpty { throw ValidationError("--wait requires live verification. Omit the after-file.") }
        if wait.contains(where: { $0 < 0 }) { throw ValidationError("--wait must be zero or greater.") }
    }

    func run() async throws {
        let document = try await volumes.verifier.verify(beforeFile: beforeFile, afterFile: afterFile, wait: wait,
                                                         checkProjects: checkProject)
        if display.json { try CLIOutput.json(document) }
        else { try CLIOutput.text(TextFormatter.reclaimVerification(document, style: display.stdout)) }
        if strict && (!document.integrity.passed || !document.isComplete) { throw ExitCode.failure }
    }
}
