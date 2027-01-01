import ArgumentParser
import Foundation
import SweepPkgCore

struct TargetOptions: ParsableArguments {
    @Option(help: "Explicit target: host, docker:<instance>, or vm:<instance>.") var target: String?
    @Option(help: "Absolute virtual environment path inside the target.") var venv: String?
    @Flag(name: .customLong("allow-exec"), help: "Authorize running the target's existing Python tool.") var allowExec = false
    @Option(name: .customLong("docker-host"), help: "Authorized local Docker unix socket URI.") var dockerHost: String?

    func validateSelection(_ selection: ProviderOptions) throws {
        guard let target else {
            if venv != nil || allowExec || dockerHost != nil { throw ValidationError("--venv, --allow-exec and --docker-host require --target") }
            return
        }
        try validateTargetName(target)
        guard !target.hasPrefix("image:") else { throw ValidationError("Images only support targets inspect") }
        try validateEndpoint(target: target, endpoint: dockerHost)
        guard allowExec else { throw ValidationError("--target collection requires --allow-exec") }
        guard let venv, venv.hasPrefix("/") else { throw ValidationError("--target requires --venv with an absolute path") }
        guard selection.provider.isEmpty || selection.provider == ["pip"], selection.envPath.isEmpty,
              !selection.onlyEnvPath, !selection.currentEnvOnly, !selection.noRegistry, !selection.localMetadata else {
            throw ValidationError("Explicit targets only support pip --venv; host environment selection options conflict")
        }
    }

    func scan() async throws -> SnapshotDocument {
        guard let target, let venv else { throw ValidationError("Target scan requires --target and --venv") }
        let result = try await TargetRuntime().scan(target: target, venv: venv, allowExec: allowExec, dockerHost: dockerHost)
        let parts = result.target.platform.split(separator: "/", maxSplits: 1).map(String.init)
        let host = result.target.kind == "host" ? HostInfo.current() : HostInfo(os: parts.first ?? "unknown", osVersion: "unknown", arch: parts.count > 1 ? parts[1] : "unknown")
        return SnapshotDocument(scope: result.providers.map(\.id), host: host, providers: result.providers, target: result.target)
    }

    func diagnostics(_ snapshot: SnapshotDocument) {
        for provider in snapshot.providers {
            if let message = provider.error ?? provider.warning { CLIOutput.error("\(provider.id): \(message)") }
            for env in provider.environments ?? [] {
                if let message = env.error ?? env.warning, message != provider.error, message != provider.warning {
                    CLIOutput.error("\(provider.id) [\(env.id)]: \(message)")
                }
            }
        }
    }

    func enforceStrict(_ snapshot: SnapshotDocument, selection: ProviderOptions) throws {
        if selection.strict && (snapshot.target?.dependenciesComplete == false || snapshot.providers.contains(where: { $0.status == .failed || !$0.complete || ($0.environments ?? []).contains { $0.status == .failed || !$0.complete } })) {
            throw StrictScanFailure()
        }
    }
}

struct TargetsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "targets", abstract: "Inspect authorized target identities.", subcommands: [TargetListCommand.self, TargetInspectCommand.self, TargetRegisterCommand.self])
}

struct TargetListCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list")
    @Option(help: "Runtime to list: host, docker, vm, image.") var kind: String = "host"
    @Option(name: .customLong("docker-host")) var dockerHost: String?
    @Flag var json = false
    func run() async throws {
        try validateEndpoint(target: kind == "docker" || kind == "image" ? kind + ":list" : kind, endpoint: dockerHost)
        guard ["host", "docker", "vm", "image"].contains(kind) else { throw ValidationError("Unknown target kind") }
        let result = try await TargetRuntime().list(kind: kind, dockerHost: dockerHost)
        if json { try CLIOutput.json(TargetsDocument(kind: "targets", targets: result.targets, failures: result.failures)) }
        else {
            for target in result.targets {
                try CLIOutput.text("\(target.kind):\(target.name) \(target.id) \(target.state) \(target.platform)\n")
            }
            for failure in result.failures {
                let candidates = failure.candidates.isEmpty ? "" : "; candidates: " + failure.candidates.joined(separator: ", ")
                CLIOutput.error("\(kind):\(failure.name): \(failure.reason)\(candidates)")
            }
        }
    }
}
struct TargetInspectCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "inspect")
    @Argument var target: String
    @Option(name: .customLong("docker-host")) var dockerHost: String?
    @Flag var json = false
    func run() async throws {
        try validateEndpoint(target: target, endpoint: dockerHost)
        try validateTargetName(target)
        let value = try await TargetRuntime().inspect(target: target, dockerHost: dockerHost)
        if json { try CLIOutput.json(TargetsDocument(kind: "target_inspect", targets: [value])) }
        else { try CLIOutput.text("\(value.kind):\(value.name) \(value.id) \(value.state) \(value.platform)\n") }
    }
}
struct TargetRegisterCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "register")
    @Argument var target: String
    @Option(name: .customLong("docker-host")) var dockerHost: String?
    @Flag var apply = false
    @Flag var json = false
    func run() async throws {
        guard target.hasPrefix("docker:") else {
            throw ValidationError("Target registration only supports docker:<instance>; use targets inspect for other targets")
        }
        try validateEndpoint(target: target, endpoint: dockerHost)
        try validateTargetName(target)
        let value = try await TargetRuntime().register(target: target, dockerHost: dockerHost, apply: apply)
        if json { try CLIOutput.json(TargetsDocument(kind: "target_registration", targets: [value], applied: apply)) }
        else { try CLIOutput.text("\(apply ? "registered" : "preview") \(value.kind):\(value.name) \(value.id)\n") }
    }
}

struct CompareCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "compare", abstract: "Compare 2–3 offline snapshots by explicit project role.")
    @Argument var files: [String]
    @Option(help: "Project role shared by the selected pip virtual environments, e.g. tests.") var role: String
    @Flag var json = false
    func run() throws {
        guard (2...3).contains(files.count), !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError("compare requires 2–3 snapshots and a nonempty project role")
        }
        let snapshots = try files.map { try SnapshotStore.load(from: URL(fileURLWithPath: $0)) }
        let document = try EnvironmentComparisonDocument(snapshots: snapshots, files: files, role: role)
        if json { try CLIOutput.json(document) }
        else {
            for pair in document.pairs {
                try CLIOutput.text("\(pair.beforeFile) → \(pair.afterFile) [\(role)]\n")
                for row in pair.differences { try CLIOutput.text("\(row.category) \(row.name): \(row.before.joined(separator: ", ")) → \(row.after.joined(separator: ", "))\n") }
                for issue in pair.incomparable { try CLIOutput.text("incomparable: \(issue)\n") }
            }
        }
    }
}

struct TargetsDocument: Encodable {
    let schemaVersion = SweepPkgSchema.currentVersion
    let generatedAt = SweepPkgJSON.timestamp()
    let tool = ToolInfo()
    let kind: String
    let targets: [TargetIdentity]
    let applied: Bool?
    let failures: [TargetListingFailure]?

    init(kind: String, targets: [TargetIdentity], applied: Bool? = nil, failures: [TargetListingFailure]? = nil) {
        self.kind = kind
        self.targets = targets
        self.applied = applied
        self.failures = failures
    }
}

private func validateEndpoint(target: String?, endpoint: String?) throws {
    guard target?.hasPrefix("docker:") == true || target?.hasPrefix("image:") == true else {
        guard endpoint == nil else { throw ValidationError("--docker-host requires a docker or image target") }
        return
    }
    guard let endpoint, endpoint.hasPrefix("unix:///"), let url = URL(string: endpoint),
          url.scheme == "unix", url.host == nil || url.host == "", url.query == nil,
          url.fragment == nil, !url.path.isEmpty else {
        throw ValidationError("Docker and image inspection require --docker-host unix:///absolute/socket")
    }
}

private func validateTargetName(_ target: String) throws {
    if target == "host" { return }
    let parts = target.split(separator: ":", maxSplits: 1)
    guard parts.count == 2, ["docker", "vm", "image"].contains(String(parts[0])),
          !parts[1].isEmpty, !parts[1].hasPrefix("-"),
          !target.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
        throw ValidationError("Unknown target; use host, docker:<instance>, vm:<instance>, or image:<reference>")
    }
}
