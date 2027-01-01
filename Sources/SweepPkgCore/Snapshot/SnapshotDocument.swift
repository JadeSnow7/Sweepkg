import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum SweepPkgSchema {
    public static let currentVersion = 2
}

public enum SweepPkgJSON {
    public static func timestamp(_ date: Date = Date()) -> String {
        date.formatted(.iso8601)
    }

    public static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}

public struct ToolInfo: Codable, Equatable, Sendable {
    public let name: String
    public let version: String

    public init(name: String = "sweep-pkg", version: String = SweepPkgVersion.current) {
        self.name = name
        self.version = version
    }
}

public struct HostInfo: Codable, Equatable, Sendable {
    public let os: String
    public let osVersion: String
    public let arch: String

    public init(os: String, osVersion: String, arch: String) {
        self.os = os
        self.osVersion = osVersion
        self.arch = arch
    }

    public static func current() -> Self {
        #if os(Linux)
        let os = "Linux"
        #else
        let os = "macOS"
        #endif
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var system = utsname()
        let status = uname(&system)
        precondition(status == 0, "uname failed")
        let machine = withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return Self(
            os: os,
            osVersion: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            arch: machine == "aarch64" ? "arm64" : machine
        )
    }
}

public struct PackageRecord: Codable, Equatable, Sendable {
    public let name: String
    public let version: String
    public let installPath: String?
    public let environmentId: String?
    public let fingerprint: String?
    public let instanceId: String?
    public let dependencies: [String]?

    public init(
        name: String, version: String, installPath: String? = nil,
        environmentId: String? = nil, fingerprint: String? = nil, instanceId: String? = nil,
        dependencies: [String]? = nil
    ) {
        self.name = name
        self.version = version
        self.installPath = installPath
        self.environmentId = environmentId
        self.fingerprint = fingerprint
        self.instanceId = instanceId
        self.dependencies = dependencies
    }

    fileprivate static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.name.lowercased(), lhs.version, lhs.name, lhs.environmentId ?? "", lhs.installPath ?? "", lhs.instanceId ?? "")
        < (rhs.name.lowercased(), rhs.version, rhs.name, rhs.environmentId ?? "", rhs.installPath ?? "", rhs.instanceId ?? "")
    }
}

public enum ProviderScanStatus: String, Codable, Sendable {
    case ok, notInstalled, failed

    static func fields(_ status: PackageScanResult.Status) -> (Self, String?) {
        switch status {
        case .ok: (.ok, nil)
        case .notInstalled: (.notInstalled, nil)
        case .failed(let message): (.failed, message)
        }
    }
}

public struct EnvironmentScanRecord: Codable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let kind: EnvironmentKind
    public let executablePath: String
    public let rootPath: String?
    public let status: ProviderScanStatus
    public let complete: Bool
    public let error: String?
    public let warning: String?
    public let scanDurationMs: Int

    public init(_ result: EnvironmentScanResult) {
        id = result.id
        label = result.label
        kind = result.kind
        executablePath = result.executablePath
        rootPath = result.rootPath
        (status, error) = ProviderScanStatus.fields(result.status)
        complete = status != .failed && result.isComplete
        warning = result.warning
        scanDurationMs = max(0, Int((result.scanDuration * 1000).rounded()))
    }
}

public struct ProviderScanRecord: Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let status: ProviderScanStatus
    public let complete: Bool
    public let error: String?
    public let warning: String?
    public let executablePath: String?
    public let scanDurationMs: Int
    public let environments: [EnvironmentScanRecord]?
    public private(set) var packages: [PackageRecord]

    func matchingPackages(containing filter: PackageNameFilter) -> Self {
        var result = self
        result.packages = packages.filter { filter.matches($0.name) }
        return result
    }

    public init(_ result: PackageScanResult) {
        self.init(result, dependencies: nil)
    }

    public init(_ result: PackageScanResult, dependencies: DependencyCollectionResult? = nil) {
        id = result.providerID
        displayName = result.displayName
        warning = result.warning
        executablePath = result.executablePath
        scanDurationMs = max(0, Int((result.scanDuration * 1000).rounded()))
        (status, error) = ProviderScanStatus.fields(result.status)
        environments = status == .notInstalled ? [] : result.environments.map(EnvironmentScanRecord.init)
        complete = status != .failed && result.isComplete
        packages = status == .ok ? result.packages.map {
            PackageRecord(
                name: $0.name, version: $0.version, installPath: $0.installPath,
                environmentId: $0.environmentId, fingerprint: $0.fingerprint, instanceId: $0.instanceId,
                dependencies: dependencies?.byInstanceId[$0.analysisKey]?.directDependencies
            )
        }.sorted(by: PackageRecord.precedes) : []
    }
}

public struct SnapshotDocument: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let kind: String
    public let generatedAt: String
    public let tool: ToolInfo
    public let scope: [String]
    public let host: HostInfo
    public let providers: [ProviderScanRecord]
    public let target: TargetIdentity?

    public init(
        generatedAt: String = SweepPkgJSON.timestamp(), tool: ToolInfo = ToolInfo(),
        scope: [String], host: HostInfo = .current(), providers: [ProviderScanRecord], target: TargetIdentity? = nil
    ) {
        schemaVersion = SweepPkgSchema.currentVersion
        kind = target == nil ? "snapshot" : "target_snapshot"
        self.target = target
        self.generatedAt = generatedAt
        self.tool = tool
        self.scope = scope
        self.host = host
        self.providers = providers
    }

    public init(results: [PackageScanResult], dependencies: DependencyCollectionResult?,
                generatedAt: String = SweepPkgJSON.timestamp()) {
        var recorded = dependencies
        if let dependencies, results.contains(where: { $0.localDependencies != nil }) {
            let omitted = DependencyGraph(results: results, metadata: dependencies).ambiguousSnapshotSources
            if !omitted.isEmpty {
                recorded = .init(byInstanceId: dependencies.byInstanceId.filter { !omitted.contains($0.key) })
            }
        }
        let records = results.map { ProviderScanRecord($0, dependencies: recorded) }
        self.init(generatedAt: generatedAt, scope: records.map(\.id), providers: records)
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try fields.decode(Int.self, forKey: .schemaVersion)
        guard (1...SweepPkgSchema.currentVersion).contains(schemaVersion) else {
            throw SnapshotError.unsupportedSchemaVersion(found: schemaVersion, supported: SweepPkgSchema.currentVersion)
        }
        kind = try fields.decode(String.self, forKey: .kind)
        guard kind == "snapshot" || (kind == "target_snapshot" && schemaVersion == 2) else { throw SnapshotError.unexpectedKind(found: kind) }
        if kind == "snapshot" {
            guard !fields.contains(.target) else { throw SnapshotError.invalidDocument(file: "", detail: "snapshot must not contain target, including null") }
            target = nil
        } else {
            target = try fields.decode(TargetIdentity.self, forKey: .target)
            guard let target, ["host", "docker", "vm"].contains(target.kind), !target.id.isEmpty,
                  !target.name.isEmpty, !target.platform.isEmpty else {
                throw SnapshotError.invalidDocument(file: "", detail: "Incomplete or unsupported target identity")
            }
        }

        generatedAt = try fields.decode(String.self, forKey: .generatedAt)
        tool = try fields.decode(ToolInfo.self, forKey: .tool)
        scope = try fields.decode([String].self, forKey: .scope)
        host = try fields.decode(HostInfo.self, forKey: .host)
        providers = try fields.decode([ProviderScanRecord].self, forKey: .providers)
        if let target {
            func invalid(_ detail: String) -> SnapshotError { .invalidDocument(file: "", detail: detail) }
            guard !scope.isEmpty, Set(scope).count == scope.count,
                  Set(providers.map(\.id)).count == providers.count,
                  Set(scope) == Set(providers.map(\.id)) else { throw invalid("Target scope and provider records must be unique and complete") }
            if target.verified && !target.hasVerifiedContinuityEvidence {
                throw invalid("Verified target requires a running Docker instance with native ID, matching identity hash, endpoint, user and session evidence")
            }
            for provider in providers {
                let environments = provider.environments ?? []
                guard Set(environments.map(\.id)).count == environments.count else { throw invalid("Duplicate target environments") }
                if provider.status == .ok && provider.complete && environments.isEmpty { throw invalid("Complete target scan requires environment coverage") }
                let ids = Set(environments.map(\.id))
                guard provider.packages.allSatisfy({ $0.environmentId.map(ids.contains) == true }) else { throw invalid("Target packages require a known environmentId") }
            }
        }
    }
}

// Shared by file decoding and in-memory comparison so construction cannot bypass identity checks.
extension TargetIdentity {
    var hasVerifiedContinuityEvidence: Bool {
        guard verified, kind == "docker", state == "running",
              let user, !user.isEmpty, let restartToken, !restartToken.isEmpty,
              let nativeID, nativeID.count == 64, nativeID.allSatisfy({ $0.isHexDigit }),
              let endpoint, endpoint.hasPrefix("unix:///"), let url = URL(string: endpoint),
              url.scheme == "unix", url.host == nil || url.host == "", url.query == nil,
              url.fragment == nil, !url.path.isEmpty else { return false }
        return id == "docker:" + SHA256Hasher.hexPrefix(endpoint + "|" + nativeID, byteCount: 16)
    }
}
