import ArgumentParser
import SweepPkgCore

struct DiskCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "disk", abstract: "Measure a disk tree by category and safety.")

    @Argument(help: "Directory or file to measure.", completion: .directory) var path = "."
    @OptionGroup var options: DiskOptions
    @OptionGroup var display: DisplayOptions

    func run() throws {
        let document: DiskTreeDocument
        if options.localMetadata {
            document = try options.report(root: path).document
        } else {
            document = try DiskTreeAnalyzer().analyze(targetPath: path, maxDepth: options.maxDepth,
                                                      topChildren: options.topChildren, minPercent: options.minPercent)
        }
        if display.json {
            try CLIOutput.json(document)
        } else {
            document.warnings.forEach(CLIOutput.error)
            try CLIOutput.text(TextFormatter.disk(document, style: display.stdout))
        }
    }
}

struct DiskOptions: ParsableArguments {
    @Flag(help: "Use this root and volume counters only. Skip process, pnpm and snapshot probes.") var localMetadata = false

    func report(root: String) throws -> ResourceReport<DiskTreeDocument> {
        let analyzer = localMetadata ? DiskTreeAnalyzer.localMetadata : DiskTreeAnalyzer()
        return try analyzer.report(root: root, maxDepth: maxDepth, topChildren: topChildren, minPercent: minPercent)
    }

    @Option(parsing: .unconditional, help: "Levels of children to display. The full tree is measured.") var maxDepth = 3
    @Option(parsing: .unconditional, help: "Maximum individual children shown per directory.") var topChildren = 12
    @Option(parsing: .unconditional, help: "Fold children below this percentage of their parent.") var minPercent = 0.5

    func validate() throws {
        if maxDepth < 0 { throw ValidationError("--max-depth must be zero or greater.") }
        if topChildren < 1 { throw ValidationError("--top-children must be one or greater.") }
        if !(0...100).contains(minPercent) { throw ValidationError("--min-percent must be between 0 and 100.") }
    }
}
