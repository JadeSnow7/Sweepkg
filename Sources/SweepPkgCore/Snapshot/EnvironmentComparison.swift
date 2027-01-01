import Foundation

public struct EnvironmentComparisonDocument: Encodable, Sendable {
    public let schemaVersion = SweepPkgSchema.currentVersion
    public let kind = "environment_comparison"
    public let tool = ToolInfo()
    public let generatedAt = SweepPkgJSON.timestamp()
    public let role: String
    public let files: [String]
    public let pairs: [EnvironmentComparisonPair]

    public init(snapshots: [SnapshotDocument], files: [String], role: String) throws {
        guard (2...3).contains(snapshots.count), snapshots.count == files.count,
              !role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SnapshotError.invalidDocument(file: "", detail: "compare requires 2–3 snapshots and an explicit project role")
        }
        self.role = role
        self.files = files
        var pairs: [EnvironmentComparisonPair] = []
        for left in 0..<snapshots.count {
            for right in (left + 1)..<snapshots.count {
                pairs.append(EnvironmentComparisonPair(before: snapshots[left], after: snapshots[right], beforeFile: files[left], afterFile: files[right]))
            }
        }
        self.pairs = pairs
    }
}

public struct EnvironmentComparisonPair: Encodable, Sendable {
    public let beforeTarget: TargetIdentity?
    public let afterTarget: TargetIdentity?
    public let beforeFile: String
    public let afterFile: String
    public let incomparable: [String]
    public let differences: [EnvironmentDifference]

    init(before: SnapshotDocument, after: SnapshotDocument, beforeFile: String, afterFile: String) {
        beforeTarget = before.target
        afterTarget = after.target
        self.beforeFile = beforeFile
        self.afterFile = afterFile
        var issues: [String] = []
        var differences: [EnvironmentDifference] = []
        func selected(_ snapshot: SnapshotDocument, side: String) -> (ProviderScanRecord, EnvironmentScanRecord)? {
            let providers = snapshot.providers.filter { $0.id == "pip" }
            guard snapshot.scope.contains("pip"), providers.count == 1, let provider = providers.first else {
                issues.append("\(side): pip scope missing or ambiguous")
                return nil
            }
            guard provider.status == .ok else {
                issues.append("\(side): pip scan failed: \(provider.error ?? provider.warning ?? provider.status.rawValue)")
                return nil
            }
            let environments = (provider.environments ?? []).filter { $0.kind == .venv }
            guard environments.count == 1, let env = environments.first else {
                issues.append("\(side): project role requires exactly one pip venv; candidates: \(environments.map(\.id).joined(separator: ", "))")
                return nil
            }
            guard provider.complete, env.status == .ok, env.complete else {
                issues.append("\(side): pip/\(env.id) failed or incomplete: \(env.error ?? provider.error ?? env.warning ?? provider.warning ?? "unknown coverage")")
                return nil
            }
            if snapshot.target?.dependenciesComplete == false { issues.append("\(side): dependency coverage incomplete; package inventory remains comparable") }
            return (provider, env)
        }
        let old = selected(before, side: "before")
        let new = selected(after, side: "after")
        if let (oldProvider, oldEnv) = old, let (newProvider, newEnv) = new {
            func record(_ category: String, _ name: String, _ old: [String], _ new: [String]) {
                if old != new { differences.append(.init(category: category, name: name, before: old, after: new)) }
            }
            record("path", "venv", [oldEnv.rootPath ?? oldEnv.executablePath], [newEnv.rootPath ?? newEnv.executablePath])
            if let oldInterpreter = before.target?.interpreterVersion, let newInterpreter = after.target?.interpreterVersion {
                record("interpreter", "python", [oldInterpreter], [newInterpreter])
            } else { issues.append("interpreter: version evidence unavailable on one or both sides") }
            record("platform", "platform", [before.target?.platform ?? "\(before.host.os)/\(before.host.arch)"], [after.target?.platform ?? "\(after.host.os)/\(after.host.arch)"])
            let normalize = PackageNameNormalizer.pep503
            let oldPackages = Dictionary(grouping: oldProvider.packages.filter { $0.environmentId == oldEnv.id }, by: { normalize($0.name) })
            let newPackages = Dictionary(grouping: newProvider.packages.filter { $0.environmentId == newEnv.id }, by: { normalize($0.name) })
            for name in Set(oldPackages.keys).union(newPackages.keys).sorted() {
                let old = oldPackages[name] ?? []
                let new = newPackages[name] ?? []
                guard old.count <= 1, new.count <= 1 else {
                    issues.append("package \(name): ambiguous normalized package name")
                    continue
                }
                record(old.isEmpty || new.isEmpty ? "unique" : "version", name, old.map(\.version), new.map(\.version))
                if let oldDeps = old.first?.dependencies, let newDeps = new.first?.dependencies {
                    record("dependencies", name, Set(oldDeps.map(normalize)).sorted(), Set(newDeps.map(normalize)).sorted())
                } else if !old.isEmpty && !new.isEmpty { issues.append("package \(name): dependency evidence unavailable") }
                if let oldPath = old.first?.installPath, let newPath = new.first?.installPath {
                    record("path", name, [oldPath], [newPath])
                }
            }
        }
        incomparable = issues
        self.differences = differences
    }
}

public struct EnvironmentDifference: Encodable, Sendable {
    public let category: String
    public let name: String
    public let before: [String]
    public let after: [String]
}
