import ArgumentParser
import Foundation
import SweepPkgCore

struct SaveCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "save",
        abstract: "Save installed packages to a JSON snapshot.",
        discussion: """
            Include dependency metadata by default. Saving to an existing file replaces it.

              sweep-pkg snapshot save before.json --provider npm
            """
    )

    @Argument(help: "Destination snapshot file.", completion: .file(extensions: ["json"])) var file: String
    @OptionGroup var selection: ProviderOptions
    @OptionGroup var targetOptions: TargetOptions

    @Flag(help: "Output a structured JSON save summary to stdout.") var json = false

    @Flag(name: .customLong("no-deps"), help: "Skip collecting lightweight dependency metadata.")
    var noDeps = false

    func run() async throws {
        try targetOptions.validateSelection(selection)
        if targetOptions.target != nil {
            guard !noDeps else { throw ValidationError("--no-deps conflicts with explicit target collection") }
            let snapshot = try await targetOptions.scan()
            try SnapshotStore.save(snapshot, to: URL(fileURLWithPath: file))
            if json { try CLIOutput.json(SnapshotSavedDocument(snapshot: snapshot, file: file)) }
            else {
                CLIOutput.error("saved target snapshot to \(file)")
                targetOptions.diagnostics(snapshot)
            }
            try targetOptions.enforceStrict(snapshot, selection: selection)
            return
        }
        let results = try await selection.scanResults()
        let deps = noDeps ? nil : await DependencyCollector().collect(for: results)
        deps?.warnings.forEach(CLIOutput.error)
        let snapshot = SnapshotDocument(results: results, dependencies: deps)
        let providers = snapshot.providers
        try SnapshotStore.save(snapshot, to: URL(fileURLWithPath: file))
        if json {
            try CLIOutput.json(SnapshotSavedDocument(snapshot: snapshot, file: file))
        } else {
            let count = providers.reduce(0) { $0 + $1.packages.count }
            let scanned = providers.count { $0.status == .ok }
            let packagesLabel = count == 1 ? "package" : "packages"
            let providersLabel = scanned == 1 ? "provider" : "providers"
            CLIOutput.error("saved \(count) \(packagesLabel) from \(scanned) \(providersLabel) to \(file)")
        }
        try selection.enforceStrictIfNeeded(results)
    }
}
