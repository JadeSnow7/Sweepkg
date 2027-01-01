import ArgumentParser
import Foundation
import SweepPkgCore

struct GraphCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "graph", abstract: "Export a dependency graph from a scan or two snapshots.")

    @OptionGroup var selection: ProviderOptions
    @OptionGroup var display: DisplayOptions
    @Flag(help: "Skip disk usage measurement during the scan.") var noSize = false
    @Option(parsing: .upToNextOption, help: ArgumentHelp("Compare two snapshots in chronological order.", valueName: "snapshot"),
            completion: .file(extensions: ["json"]))
    var diff: [String] = []

    func validate() throws {
        if !diff.isEmpty {
            guard diff.count == 2 else { throw ValidationError("--diff requires <before.json> <after.json>.") }
            guard selection.provider.isEmpty && selection.envPath.isEmpty && !selection.currentEnvOnly && !selection.onlyEnvPath && !selection.localMetadata else {
                throw ValidationError("--diff cannot be combined with live scan filters.")
            }
        }
    }

    func run() async throws {
        let document: GraphDocument
        var results = [PackageScanResult]()
        if diff.isEmpty {
            results = try await selection.scanResults()
            document = try await PackageGraphAnalyzer().report(results: results, includeSizes: !noSize).document
            CLIOutput.scanDiagnostics(results, style: display.stderr)
        } else {
            let before = try SnapshotStore.load(from: URL(fileURLWithPath: diff[0]))
            let after = try SnapshotStore.load(from: URL(fileURLWithPath: diff[1]))
            guard before.target == nil, after.target == nil else { throw ValidationError("graph --diff does not support target snapshots") }
            document = GraphDocument(before: before,
                                         after: after,
                                         beforeFile: diff[0], afterFile: diff[1])
        }
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.graph(document, style: display.stdout))
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
