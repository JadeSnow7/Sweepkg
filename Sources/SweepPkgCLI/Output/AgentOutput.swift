import ArgumentParser
import Dispatch
import Foundation
import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct AgentOutput: ParsableArguments {
    @Flag(help: "Return 1 after emitting a partial report.") var strict = false
    @Flag(help: "Accepted for consistency. JSON is always enabled.") var json = false

    func emit<D>(_ report: ResourceReport<D>) throws {
        try Self.emit(report, strict: strict)
    }

    static func emit<D>(_ report: ResourceReport<D>, strict: Bool, integrityPassed: Bool = true) throws {
        try Task.checkCancellation()
        try CLIOutput.json(report)
        if !integrityPassed {
            throw AgentDiagnostic("integrity_failed", "Checkpoint integrity checks failed.", 1)
        }
        switch report.coverage {
        case .complete: break
        case .unavailable: throw AgentDiagnostic("unavailable", "No usable observation. Inspect the report gaps.", 1)
        case .partial:
            let diagnostic = AgentDiagnostic("partial", "Coverage is partial. Inspect the report gaps.", strict ? 1 : 0)
            if strict { throw diagnostic }
            diagnostic.write()
        }
    }
}

private struct AgentDiagnostic: Error, Encodable {
    let schemaVersion = SweepPkgSchema.currentVersion
    let kind = "agent_diagnostic"
    let code: String
    let message: String
    let exitCode: Int32

    init(_ code: String, _ message: String, _ exitCode: Int32) {
        self.code = code
        self.message = message
        self.exitCode = exitCode
    }

    func write() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(self) {
            CLIOutput.error(String(decoding: data, as: UTF8.self))
        }
    }
}

enum AgentInvocation {
    static func run() async {
        // Own SIGINT only while running an explicit 'agent' invocation. Legacy commands keep their handlers.
        let previous = signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        let task = Task { try await SweepPkgCLI.dispatch() }
        source.setEventHandler { task.cancel() }
        source.resume()
        defer {
            source.cancel()
            signal(SIGINT, previous)
        }
        let diagnostic: AgentDiagnostic
        do {
            try await task.value
            return
        } catch let issue as AgentDiagnostic {
            diagnostic = issue
        } catch is CancellationError {
            diagnostic = .init("cancelled", "Observation was cancelled.", 130)
        } catch {
            let status = SweepPkgCLI.exitCode(for: error)
            if status == .success { SweepPkgCLI.exit(withError: error) }
            if status == .validationFailure || error is ProjectInspectionError {
                diagnostic = .init("invalid_arguments", SweepPkgCLI.message(for: error), 2)
            } else {
                diagnostic = .init("report_failed", error.localizedDescription, 1)
            }
        }
        diagnostic.write()
        Foundation.exit(diagnostic.exitCode)
    }
}
