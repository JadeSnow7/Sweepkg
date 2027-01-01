import ArgumentParser
import SweepPkgCore

struct TaskCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "task", abstract: "Record and compare an explicitly scoped agent task without changing its environment.", subcommands: [TaskBeginCommand.self, TaskInspectCommand.self, TaskFinishCommand.self])
}

struct TaskDisplayOptions: ParsableArguments {
    @Flag(help: "Omit details from display; explicitly written evidence stays complete.") var summary = false
    @Flag(help: "Return 1 after displaying a partially collected report.") var strict = false
    @OptionGroup var display: DisplayOptions

    func emit(_ document: TaskRecordDocument) throws {
        if display.json { try CLIOutput.json(summary ? document.summarized() : document) }
        else {
            var lines = ["Task \(document.taskID) · \(document.kind) · \(document.coverage)",
                         "Scope \(document.scope.target) \(document.projectRoot)",
                         "Comparison \(document.comparability) · changes \(document.summary.changeCount) · confirmed \(document.summary.confirmedCount)",
                         "Budget \(document.budget.status) · growth \(document.budget.growthBytes.map(String.init) ?? "unknown") bytes"]
            if !summary {
                lines += (document.changes ?? []).map { "\($0.category) \($0.source) · \($0.attribution) · before \($0.before?.value ?? "absent") · after \($0.after?.value ?? "absent")" }
                lines += (document.evidence ?? []).map { "Evidence \($0.id) \($0.source)" }
            }
            lines += document.gaps.map { "Gap \($0.code) · \($0.reason)" }
            lines.append("Next query " + document.nextQuery.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " "))
            try CLIOutput.text(lines.joined(separator: "\n"))
        }
        if document.coverage == "unavailable" || strict && document.coverage == "partial" { throw ExitCode.failure }
    }
}

struct TaskBeginCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "begin", abstract: "Create a complete independent task baseline exclusively; never run project code.")
    @Option(help: "Explicit project directory.", completion: .directory) var project: String
    @Option(help: "Optional ancestor recognition boundary; defaults to PROJECT.", completion: .directory) var root: String?
    @Option(help: "Controller task identifier.") var id: String
    @Option(help: "New independent evidence file; parent must already exist.") var out: String
    @Option(name: .customLong("pid"), help: "Restrict process observation to this PID; repeatable.") var pids: [Int32] = []
    @Option(help: "Positive budget for same-scope deduplicated occupancy growth, in bytes.") var budgetBytes: Int64?
    @OptionGroup var options: TaskDisplayOptions

    func validate() throws {
        guard !id.isEmpty, !project.isEmpty, pids.allSatisfy({ $0 > 0 }), budgetBytes.map({ $0 > 0 }) != false else {
            throw ValidationError("Task ID/project must be nonempty; PID and budget must be positive integers.")
        }
    }
    func run() async throws {
        let document: TaskRecordDocument
        do { document = try await TaskInspector().begin(project: project, root: root, id: id, output: out, pids: pids.isEmpty ? nil : pids, budgetBytes: budgetBytes) }
        catch let error as ProjectInspectionError { throw ValidationError(error.localizedDescription) }
        try options.emit(document)
    }
}

struct TaskEvidenceOptions: ParsableArguments {
    @Option(help: "Explicit v2 snapshot before the task; must be paired with --after-snapshot.") var beforeSnapshot: String?
    @Option(help: "Explicit v2 snapshot after the task; must be paired with --before-snapshot.") var afterSnapshot: String?
    @Option(help: "Explicit controller receipt or legacy receipt file; repeatable. Never follows paths inside receipts.") var receipt: [String] = []
    @Option(name: .customLong("receipt-sha256"), help: "Independently saved SHA256 of exact controller receipt bytes; repeatable. A digest from the receipt itself is not independent evidence.") var receiptSHA256: [String] = []
    func validate() throws {
        guard (beforeSnapshot == nil) == (afterSnapshot == nil), receiptSHA256.allSatisfy({ $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }) else {
            throw ValidationError("Both snapshot paths must be supplied together; each receipt SHA256 must contain exactly 64 hexadecimal characters.")
        }
    }
}

struct TaskInspectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "inspect", abstract: "Observe the original baseline scope without modifying the baseline or writing a report.")
    @Argument(help: "Independent task baseline file.") var baseline: String
    @OptionGroup var evidence: TaskEvidenceOptions
    @OptionGroup var options: TaskDisplayOptions
    func run() async throws {
        let document = try await TaskInspector().inspect(baseline: baseline, beforeSnapshot: evidence.beforeSnapshot,
            afterSnapshot: evidence.afterSnapshot, receipts: evidence.receipt, receiptSHA256: evidence.receiptSHA256)
        try options.emit(document)
    }
}

struct TaskFinishCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "finish", abstract: "Write a complete task report exclusively to a new independent file, preserving the baseline.")
    @Argument(help: "Independent task baseline file.") var baseline: String
    @Option(help: "New independent evidence file; never overwrites existing files.") var out: String
    @OptionGroup var evidence: TaskEvidenceOptions
    @OptionGroup var options: TaskDisplayOptions
    func run() async throws {
        let document = try await TaskInspector().inspect(baseline: baseline, output: out, beforeSnapshot: evidence.beforeSnapshot,
            afterSnapshot: evidence.afterSnapshot, receipts: evidence.receipt, receiptSHA256: evidence.receiptSHA256)
        try options.emit(document)
    }
}
