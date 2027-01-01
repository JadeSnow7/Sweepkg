import Foundation

public struct TargetIdentity: Codable, Equatable, Sendable {
  public var dependenciesComplete: Bool?
  public let supportStatus: String
  public var accessLimitations: [String]
  public var executionAuthorized: Bool
  public let nativeID: String?
  public let allowsGuestExecution: Bool
  public let kind: String
  public let id: String
  public let name: String
  public var platform: String
  public var verified: Bool
  public var user: String?
  public var mounts: [String]
  public let state: String
  public var interpreter: String?
  public var interpreterVersion: String?
  public let imageID: String?
  public let tags: [String]
  public let contentDigests: [String]
  public let references: [String]
  public let platformCandidates: [String]
  public var metadataComplete: Bool
  public let restartToken: String?
  public let endpoint: String?

  public init(
    kind: String, id: String, name: String, platform: String, verified: Bool = false,
    user: String? = nil, mounts: [String] = [], state: String = "unknown",
    interpreter: String? = nil, restartToken: String? = nil, endpoint: String? = nil,
    interpreterVersion: String? = nil, imageID: String? = nil, tags: [String] = [],
    contentDigests: [String] = [], references: [String] = [], nativeID: String? = nil,
    allowsGuestExecution: Bool = true, platformCandidates: [String] = [],
    metadataComplete: Bool = true, dependenciesComplete: Bool? = nil,
    supportStatus: String = "unprobed", accessLimitations: [String] = [],
    executionAuthorized: Bool = false
  ) {
    self.dependenciesComplete = dependenciesComplete
    self.supportStatus = supportStatus
    self.accessLimitations = accessLimitations
    self.executionAuthorized = executionAuthorized
    self.platformCandidates = platformCandidates
    self.metadataComplete = metadataComplete
    self.nativeID = nativeID
    self.allowsGuestExecution = allowsGuestExecution
    self.kind = kind
    self.id = id
    self.name = name
    self.platform = platform
    self.verified = verified
    self.user = user
    self.mounts = mounts
    self.state = state
    self.interpreterVersion = interpreterVersion
    self.imageID = imageID
    self.tags = tags
    self.contentDigests = contentDigests
    self.references = references
    self.interpreter = interpreter
    self.restartToken = restartToken
    self.endpoint = endpoint
  }
}

public struct TargetListingFailure: Codable, Equatable, Sendable {
  public let name: String
  public let reason: String
  public let candidates: [String]
}

public struct TargetListingResult: Sendable {
  public let targets: [TargetIdentity]
  public let failures: [TargetListingFailure]
}

public struct TargetScanResult: Sendable {
  public let target: TargetIdentity
  public let providers: [ProviderScanRecord]
}

public enum TargetRuntimeError: Error, LocalizedError, Equatable {
  case invalidRequest, localEndpointRequired, executionNotAuthorized, unavailable, malformedOutput,
    changedDuringScan
  case toolMissing, timedOut, truncated, permissionDenied, stopped, forwardingRestricted,
    insufficientEvidence, unsupported
  case ambiguous([String])
  public var errorDescription: String? {
    switch self {
    case .stopped: "Target is not running; it will not be started."
    case .forwardingRestricted: "Lima credential forwarding must be explicitly disabled."
    case .insufficientEvidence: "Required user, mount or running-session evidence is missing."
    case .unsupported: "Package collection is unsupported for this target platform."
    case .toolMissing: "Required target tool could not be started."
    case .timedOut: "Target collection timed out."
    case .truncated: "Target output was truncated or incomplete."
    case .permissionDenied: "Target tool refused execution permissions."
    case .invalidRequest: "Invalid target or absolute virtual environment path."
    case .localEndpointRequired: "An explicit local unix Docker endpoint is required."
    case .executionNotAuthorized: "Reading this environment requires --allow-exec."
    case .unavailable: "Target or required tool is unavailable; no fallback was attempted."
    case .malformedOutput: "Target returned incomplete or invalid metadata."
    case .changedDuringScan:
      "Target identity, user, mounts or running session changed during collection."
    case .ambiguous(let candidates):
      "Ambiguous target; candidates: " + candidates.joined(separator: ", ")
    }
  }
}

public struct TargetRuntime: Sendable {
  private let runner: any CommandRunning
  private let registryURL: URL?
  private let dockerExecutable: String
  private let limaExecutable: String

  public init(
    runner: any CommandRunning = ProcessRunner(),
    registryURL: URL? = TargetRuntime.defaultRegistryURL,
    dockerExecutable: String = ToolLocator.find("docker")?.path ?? "/usr/local/bin/docker",
    limaExecutable: String = ToolLocator.find("limactl")?.path ?? "/usr/local/bin/limactl"
  ) {
    self.runner = runner
    self.registryURL = registryURL
    self.dockerExecutable = dockerExecutable
    self.limaExecutable = limaExecutable
  }

  public static var defaultRegistryURL: URL {
    let state =
      ProcessInfo.processInfo.environment["SWEEP_PKG_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 }
      ?? NSHomeDirectory() + "/.local/state/sweep-pkg"
    return URL(fileURLWithPath: state).appendingPathComponent("targets.json")
  }

  private func request(_ value: String) throws -> (String, String) {
    if value == "host" { return ("host", "host") }
    let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2, ["docker", "vm", "image"].contains(parts[0]),
      !parts[1].isEmpty, !parts[1].hasPrefix("-"),
      parts[1].unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
    else {
      throw TargetRuntimeError.invalidRequest
    }
    return (parts[0], parts[1])
  }

  private func dockerArgs(_ endpoint: String?) throws -> [String] {
    guard let endpoint, endpoint.hasPrefix("unix:///"), let url = URL(string: endpoint),
      url.scheme == "unix", url.host == nil || url.host == "", url.query == nil,
      url.fragment == nil, !url.path.isEmpty
    else { throw TargetRuntimeError.localEndpointRequired }
    return ["--host", endpoint]
  }

  private func run(_ executable: String, _ args: [String]) async throws -> Data {
    var environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
    if executable == limaExecutable { environment["HOME"] = NSHomeDirectory() }
    let result = await runner.run(executable: executable, arguments: args, environment: environment)
    if result.reason == .startFailed { throw TargetRuntimeError.toolMissing }
    if result.reason == .timeout { throw TargetRuntimeError.timedOut }
    if String(decoding: result.stderr, as: UTF8.self).lowercased().contains("permission denied")
      || result.exitCode == 126
    {
      throw TargetRuntimeError.permissionDenied
    }
    guard result.reason == .exit, result.exitCode == 0 else { throw TargetRuntimeError.unavailable }
    guard !result.stdoutTruncated, !result.stderrTruncated, !result.outputMayBeIncomplete else {
      throw TargetRuntimeError.truncated
    }
    return result.stdout
  }

  private static let containerFormat =
    #"[{"Id":{{json .Id}},"Name":{{json .Name}},"Image":{{json .Image}},"Platform":{{json .Platform}},"Config":{"User":{{json .Config.User}}},"State":{"Status":{{json .State.Status}},"StartedAt":{{json .State.StartedAt}}},"Mounts":{{json .Mounts}}}]"#
  private static let imageFormat =
    #"[{"Id":{{json .Id}},"Os":{{json .Os}},"Architecture":{{json .Architecture}},"RepoTags":{{json .RepoTags}},"RepoDigests":{{json .RepoDigests}},"Manifests":{{json (index . "Manifests")}}}]"#

  private func objects(_ data: Data) throws -> [[String: Any]] {
    do {
      if let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
        return array
      }
      throw TargetRuntimeError.malformedOutput
    } catch { throw TargetRuntimeError.malformedOutput }
  }

  public func inspect(target: String, dockerHost: String? = nil) async throws -> TargetIdentity {
    let (kind, name) = try request(target)
    var identity: TargetIdentity
    if kind == "host" {
      let host = HostInfo.current()
      // A hostname is not an instance identity. Host observations remain weak until a stable machine identifier is available.
      identity = TargetIdentity(
        kind: kind, id: "host:" + ProcessInfo.processInfo.hostName,
        name: "host", platform: host.os + "/" + host.arch, user: NSUserName(), state: "running",
        supportStatus: "supported", accessLimitations: ["execution_not_authorized"])
    } else if kind == "vm" {
      let rows = try await limaObjects(name: name)
      let matches = rows.filter { $0["name"] as? String == name }
      guard matches.count == 1, let row = matches.first else {
        throw TargetRuntimeError.unavailable
      }
      guard let directory = row["dir"] as? String, !directory.isEmpty else {
        throw TargetRuntimeError.malformedOutput
      }
      let config = row["config"] as? [String: Any] ?? [:]
      let ssh = config["ssh"] as? [String: Any] ?? [:]
      let user = config["user"] as? [String: Any] ?? [:]
      let mounts = config["mounts"] as? [[String: Any]]
      let mountEvidence =
        mounts?.map { mount -> String in
          let location = mount["location"] as? String ?? "unknown"
          let point = mount["mountPoint"] as? String ?? "unknown"
          let writable = (mount["writable"] as? Bool).map { String($0) } ?? "unknown"
          return [location, point, writable].joined(separator: ":")
        }.sorted() ?? ["unknown"]
      let state = (row["status"] as? String ?? "unknown").lowercased()
      let linux = (config["os"] as? String)?.lowercased() == "linux"
      let forwardingDisabled = (ssh["forwardAgent"] as? Bool) == false
      let evidence =
        (mounts?.allSatisfy {
          $0["location"] is String && $0["mountPoint"] is String && $0["writable"] is Bool
        } ?? false) && (row["hostAgentPID"] as? Int ?? 0) > 0 && user["name"] is String
      let executable = linux && forwardingDisabled && evidence && state == "running"
      var limitations = ["execution_not_authorized", "weak_instance_identity"]
      if !linux { limitations.append("unsupported_platform") }
      if !forwardingDisabled { limitations.append("credential_forwarding_not_disabled") }
      if !evidence { limitations.append("missing_identity_or_mount_evidence") }
      if state != "running" { limitations.append("target_not_running") }
      identity = TargetIdentity(
        kind: kind, id: "vm:" + directory, name: name,
        platform: (config["os"] as? String ?? "unknown") + "/"
          + (row["arch"] as? String ?? "unknown"),
        user: user["name"] as? String, mounts: mountEvidence, state: state,
        restartToken: (row["hostAgentPID"] as? Int).map(String.init),
        allowsGuestExecution: executable, metadataComplete: evidence,
        supportStatus: linux ? "partial" : "unsupported", accessLimitations: limitations)
    } else {
      let args = try dockerArgs(dockerHost)
      let operation =
        kind == "image"
        ? ["image", "inspect", "--format", Self.imageFormat, name]
        : ["container", "inspect", "--format", Self.containerFormat, name]
      let rows = try objects(try await run(dockerExecutable, args + operation))
      guard rows.count == 1 else {
        throw TargetRuntimeError.ambiguous(rows.compactMap { $0["Id"] as? String })
      }
      let row = rows[0]
      guard let id = row["Id"] as? String, !id.isEmpty,
        kind != "docker"
          || (id.count == 64
            && id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }))
      else { throw TargetRuntimeError.malformedOutput }
      let config = row["Config"] as? [String: Any] ?? [:]
      let state = row["State"] as? [String: Any] ?? [:]
      let mounts = (row["Mounts"] as? [[String: Any]] ?? []).map {
        "\($0["Type"] as? String ?? ""):" + "\($0["Source"] as? String ?? ""):"
          + "\($0["Destination"] as? String ?? ""):" + "\($0["RW"] as? Bool ?? false)"
      }.sorted()
      var references = [String]()
      var platforms = [String]()
      if kind == "image" {
        let manifests = row["Manifests"] as? [[String: Any]] ?? []
        platforms = manifests.compactMap { manifest in
          let descriptor =
            manifest["Descriptor"] as? [String: Any] ?? manifest["descriptor"] as? [String: Any]
            ?? manifest
          let annotations = descriptor["annotations"] as? [String: String] ?? [:]
          if let kind = manifest["Kind"] as? String, kind != "image" { return nil }
          if descriptor["artifactType"] != nil
            || annotations["vnd.docker.reference.type"] == "attestation-manifest"
          {
            return nil
          }
          guard
            let platform = descriptor["platform"] as? [String: Any] ?? manifest["Platform"]
              as? [String: Any],
            let os = platform["os"] as? String, let arch = platform["architecture"] as? String
          else { return nil }
          guard os != "unknown", arch != "unknown", !os.isEmpty, !arch.isEmpty else { return nil }
          return os + "/" + arch
        }
        platforms = Array(Set(platforms)).sorted()
        if platforms.count > 1 { throw TargetRuntimeError.ambiguous(platforms.sorted()) }
        let candidates = try await run(
          dockerExecutable,
          args + [
            "container", "ls", "--all", "--no-trunc", "--filter", "ancestor=" + id, "--quiet",
          ])
        for candidate in String(decoding: candidates, as: UTF8.self).split(separator: "\n") {
          guard Self.validListedName(String(candidate), kind: "docker") else {
            throw TargetRuntimeError.malformedOutput
          }
          let records = try objects(
            try await run(
              dockerExecutable,
              args + [
                "container", "inspect", "--format",
                #"[{"Id":{{json .Id}},"Image":{{json .Image}}}]"#, String(candidate),
              ]))
          if let reference = records.first, reference["Image"] as? String == id,
            let containerID = reference["Id"] as? String
          {
            references.append(containerID)
          }
        }
      }
      let os = row["Os"] as? String ?? row["Platform"] as? String ?? "unknown"
      let arch = row["Architecture"] as? String ?? "unknown"
      let knownPlatform = os != "unknown" && arch != "unknown" && !os.isEmpty && !arch.isEmpty
      let mountRows = row["Mounts"] as? [[String: Any]]
      let mountEvidence =
        (mountRows?.allSatisfy {
          $0["Type"] is String && $0["Source"] is String && $0["Destination"] is String
            && $0["RW"] is Bool
        } ?? false)
      let started = state["StartedAt"] as? String
      let sessionEvidence = started.map { !$0.isEmpty && !$0.hasPrefix("0001-") } ?? false
      let running = state["Status"] as? String == "running"
      let canExecute =
        kind == "docker" && os.lowercased() == "linux" && running && mountEvidence
        && sessionEvidence && config["User"] is String
      var limitations = ["execution_not_authorized"]
      if kind == "image" { limitations.append("identity_only_no_package_collection") }
      if kind == "docker" && !running { limitations.append("target_not_running") }
      if kind == "docker" && (!mountEvidence || !sessionEvidence) {
        limitations.append("missing_identity_or_mount_evidence")
      }
      if !knownPlatform { limitations.append("platform_not_probed") }
      identity = TargetIdentity(
        kind: kind,
        id: "\(kind):" + SHA256Hasher.hexPrefix((dockerHost ?? "") + "|" + id, byteCount: 16),
        name: row["Name"] as? String ?? name,
        platform: os + "/" + arch,
        user: config["User"] as? String, mounts: mounts,
        state: kind == "image" ? "local" : (state["Status"] as? String ?? "unknown"),
        restartToken: state["StartedAt"] as? String, endpoint: dockerHost,
        imageID: row["Image"] as? String ?? (kind == "image" ? id : nil),
        tags: row["RepoTags"] as? [String] ?? [],
        contentDigests: row["RepoDigests"] as? [String] ?? [],
        references: references.sorted(), nativeID: id, allowsGuestExecution: canExecute,
        platformCandidates: platforms.sorted(),
        metadataComplete: knownPlatform && (kind == "image" || (mountEvidence && sessionEvidence)),
        supportStatus: kind == "image"
          ? "partial" : (os.lowercased() == "linux" ? "partial" : "unsupported"),
        accessLimitations: limitations)
    }
    let registered = kind == "docker" ? try registrations() : []
    // Lima's directory can be reused by a replacement instance, and hostnames can be reused.
    identity.verified =
      kind == "docker" && registered.contains { $0.id == identity.id && $0.kind == identity.kind }
    return identity
  }

  private func limaObjects(name: String? = nil) async throws -> [[String: Any]] {
    let data = try await run(limaExecutable, ["list", "--json"] + (name.map { [$0] } ?? []))
    return try data.split(separator: 10).map { line in
      do {
        guard let object = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
        else { throw TargetRuntimeError.malformedOutput }
        return object
      } catch { throw TargetRuntimeError.malformedOutput }
    }
  }

  public func list(kind: String, dockerHost: String? = nil) async throws -> TargetListingResult {
    if kind == "host" {
      return TargetListingResult(targets: [try await inspect(target: "host")], failures: [])
    }
    let names: [String]
    if kind == "vm" {
      names = try await limaObjects().map {
        guard let name = $0["name"] as? String else { throw TargetRuntimeError.malformedOutput }
        return name
      }
    } else if kind == "docker" || kind == "image" {
      let args = try dockerArgs(dockerHost)
      let data = try await run(
        dockerExecutable,
        args
          + (kind == "docker"
            ? ["container", "ls", "--all", "--quiet", "--no-trunc"]
            : ["image", "ls", "--quiet", "--no-trunc"]))
      names = Array(
        Set(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
      ).sorted()
    } else {
      throw TargetRuntimeError.invalidRequest
    }
    var result = [TargetIdentity]()
    var failures = [TargetListingFailure]()
    for name in names {
      do {
        guard Self.validListedName(name, kind: kind) else {
          throw TargetRuntimeError.invalidRequest
        }
        result.append(try await inspect(target: kind + ":" + name, dockerHost: dockerHost))
      } catch let error as TargetRuntimeError {
        let candidates: [String]
        if case .ambiguous(let values) = error {
          candidates = values.filter { value in
            value.range(of: #"^[A-Za-z0-9][A-Za-z0-9_./:-]*$"#, options: .regularExpression) != nil
          }
        } else {
          candidates = []
        }
        let reason: String
        switch error {
        case .ambiguous: reason = "ambiguous_target"
        case .invalidRequest: reason = "invalid_runtime_identifier"
        default: reason = error.errorDescription ?? "Target inspection failed."
        }
        failures.append(TargetListingFailure(name: name, reason: reason, candidates: candidates))
      }
    }
    return TargetListingResult(targets: result, failures: failures)
  }

  private static func validListedName(_ name: String, kind: String) -> Bool {
    switch kind {
    case "docker":
      return name.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
    case "image":
      return name.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil
    case "vm":
      return name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
    default:
      return false
    }
  }

  private struct Registration: Codable {
    let id: String
    let kind: String
  }

  private func registrations() throws -> [Registration] {
    guard let registryURL, FileManager.default.fileExists(atPath: registryURL.path) else {
      return []
    }
    return try JSONDecoder().decode([Registration].self, from: Data(contentsOf: registryURL))
  }

  public func register(target: String, dockerHost: String? = nil, apply: Bool = false) async throws
    -> TargetIdentity
  {
    var identity = try await inspect(target: target, dockerHost: dockerHost)
    if apply {
      guard let registryURL, identity.kind == "docker" else {
        throw TargetRuntimeError.invalidRequest
      }
      var values = try registrations()
      values.removeAll { $0.id == identity.id }
      values.append(Registration(id: identity.id, kind: identity.kind))
      try FileManager.default.createDirectory(
        at: registryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try writeJSONAtomically(values, to: registryURL)
      identity.verified = true
    }
    return identity
  }
}

extension TargetRuntime {
  public func scan(target: String, venv: String, allowExec: Bool, dockerHost: String? = nil)
    async throws -> TargetScanResult
  {
    guard allowExec else { throw TargetRuntimeError.executionNotAuthorized }
    guard venv.hasPrefix("/"), !venv.contains("\0"), !venv.contains("\n") else {
      throw TargetRuntimeError.invalidRequest
    }
    var before = try await inspect(target: target, dockerHost: dockerHost)
    guard before.kind != "image", before.supportStatus != "unsupported" else {
      throw TargetRuntimeError.unsupported
    }
    guard before.state == "running" else { throw TargetRuntimeError.stopped }
    if before.accessLimitations.contains("credential_forwarding_not_disabled") {
      throw TargetRuntimeError.forwardingRestricted
    }
    guard before.allowsGuestExecution else { throw TargetRuntimeError.insufficientEvidence }
    let executable = (venv as NSString).appendingPathComponent("bin/python")
    let arguments = ["-I", "-S", "-B", "-c", Self.pythonInventory, venv]
    let data: Data
    do {
      switch before.kind {
      case "host": data = try await run(executable, arguments)
      case "docker":
        guard let immutableID = before.nativeID else { throw TargetRuntimeError.malformedOutput }
        data = try await run(
          dockerExecutable,
          try dockerArgs(dockerHost) + ["exec", immutableID, executable] + arguments)
      default:
        let (_, name) = try request(target)
        data = try await run(
          limaExecutable, ["shell", "--start=false", "--workdir=/", name, executable] + arguments)
      }
    } catch {
      before.verified = false
      before.executionAuthorized = true
      before.accessLimitations.removeAll { $0 == "execution_not_authorized" }
      before.accessLimitations.append(String(describing: error))
      return TargetScanResult(
        target: before,
        providers: [
          ProviderScanRecord(
            .failed(
              providerID: "pip", displayName: "pip (Python)",
              error: (error as? TargetRuntimeError)?.errorDescription
                ?? "Environment collection failed."))
        ])
    }
    let after = try await inspect(target: target, dockerHost: dockerHost)
    guard before == after else { throw TargetRuntimeError.changedDuringScan }
    let inventory: Inventory
    do { inventory = try JSONDecoder().decode(Inventory.self, from: data) } catch {
      throw TargetRuntimeError.malformedOutput
    }
    guard inventory.root == venv, inventory.interpreter.hasPrefix("/"), !inventory.user.isEmpty
    else { throw TargetRuntimeError.malformedOutput }
    before.executionAuthorized = true
    before.accessLimitations.removeAll { $0 == "execution_not_authorized" }
    before.interpreter = inventory.interpreter
    before.interpreterVersion = inventory.version
    before.user = inventory.user
    if let platform = inventory.platform {
      before.platform = platform
      let components = platform.split(separator: "/")
      if components.count == 2 && !components.contains("unknown") {
        before.accessLimitations.removeAll { $0 == "platform_not_probed" }
        before.metadataComplete = true
      }
    }
    let environmentID = "venv:" + SHA256Hasher.hexPrefix(before.id + "|" + venv, byteCount: 16)
    var metadata = [String: PackageDependencyInfo]()
    var packages = [Package]()
    for item in inventory.packages {
      guard !item.name.isEmpty, !item.version.isEmpty, item.path.hasPrefix("/") else {
        throw TargetRuntimeError.malformedOutput
      }
      let name = PackageNameNormalizer.pep503(item.name)
      let instance =
        "pip:"
        + SHA256Hasher.hexPrefix(
          before.id + "|" + venv + "|" + name + "|" + item.version + "|" + item.path, byteCount: 16)
      let package = Package(
        name: name, version: item.version, providerID: "pip", installPath: item.path,
        environmentId: environmentID,
        fingerprint: PackageIdentity.computeFingerprint(
          normalizedPath: before.id + "|" + item.path, arch: before.platform), instanceId: instance)
      packages.append(package)
      if let dependencies = item.dependencies {
        metadata[package.analysisKey] = PackageDependencyInfo(directDependencies: dependencies)
      }
    }
    let complete = inventory.packages.allSatisfy { $0.dependencies != nil }
    before.dependenciesComplete = complete
    let warning: String? = complete ? nil : "Some dependency metadata could not be read."
    let env = EnvironmentScanResult(
      id: environmentID, label: venv, kind: .venv, executablePath: inventory.interpreter,
      rootPath: venv, status: .ok, packages: packages, warning: warning, isComplete: true)
    let result = PackageScanResult(
      providerID: "pip", displayName: "pip (Python)", status: .ok, packages: packages,
      warning: warning, isComplete: true, executablePath: inventory.interpreter, environments: [env]
    )
    return TargetScanResult(
      target: before,
      providers: [
        ProviderScanRecord(result, dependencies: DependencyCollectionResult(byInstanceId: metadata))
      ])
  }

  private struct Inventory: Decodable {
    let root: String
    let version: String?
    let platform: String?
    let interpreter: String
    let user: String
    let packages: [Entry]
    struct Entry: Decodable {
      let name: String
      let version: String
      let path: String
      let dependencies: [String]?
    }
  }

  // Isolated mode excludes user site and PYTHONPATH. Inspect metadata without importing installed packages.
  static let pythonInventory = #"""
    import sys, os, json, re, sysconfig, platform
    from importlib import metadata
    root = sys.argv[1]
    def scope_stamp():
        stamp = [os.getuid(), os.stat(root).st_dev, os.stat(root).st_ino]
        if sys.platform.startswith('linux'):
            with open('/proc/self/mountinfo', 'rb') as stream:
                stamp.append(stream.read())
            with open('/proc/sys/kernel/random/boot_id', 'rb') as stream:
                stamp.append(stream.read())
        return stamp
    initial_stamp = scope_stamp()
    if not os.path.isfile(os.path.join(root, 'pyvenv.cfg')):
        raise RuntimeError('not the requested virtual environment')
    config = sysconfig.get_paths(scheme='venv' if 'venv' in sysconfig.get_scheme_names() else 'posix_prefix', vars=dict(base=root, platbase=root))
    paths = list(dict.fromkeys([config['purelib'], config['platlib']]))
    if not all(os.path.commonpath([os.path.realpath(path), os.path.realpath(root)]) == os.path.realpath(root) and os.path.isdir(path) and os.access(path, os.R_OK | os.X_OK) for path in paths):
        raise RuntimeError('environment directories unavailable')
    from email.parser import Parser

    def inside_root(path):
        return os.path.commonpath([os.path.realpath(path), os.path.realpath(root)]) == os.path.realpath(root)

    def valid_name(value):
        return isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?', value) is not None

    # Validate the version before copying metadata into a durable result. URLs and arbitrary headers are not versions.
    version_pattern = re.compile(
        r'v?(?:[0-9]+!)?[0-9]+(?:\.[0-9]+)*'
        r'(?:[-_.]?(?:a|b|c|rc|alpha|beta|pre|preview)[-_.]?[0-9]*)?'
        r'(?:(?:-[0-9]+)|(?:[-_.]?(?:post|rev|r)[-_.]?[0-9]*))?'
        r'(?:[-_.]?dev[-_.]?[0-9]*)?(?:\+[a-z0-9]+(?:[-_.][a-z0-9]+)*)?', re.I)

    def valid_version(value):
        return isinstance(value, str) and len(value) <= 256 and version_pattern.fullmatch(value) is not None

    records = []
    for dist in metadata.distributions(path=paths):
        directory = str(dist._path)
        metadata_path = os.path.join(directory, 'METADATA')
        text = None
        headers = {}
        # Check both links before any metadata read; a linked distribution can still be identified by its local filename.
        if inside_root(directory) and inside_root(metadata_path):
            try:
                text = dist.read_text('METADATA')
                if text is not None:
                    headers = Parser().parsestr(text)
            except (OSError, UnicodeError):
                text = None
        name, version = headers.get('Name'), headers.get('Version')
        trusted_headers = valid_name(name) and valid_version(version)
        if not trusted_headers:
            stem = os.path.basename(directory)
            if stem.endswith('.dist-info') and '-' in stem[:-10]:
                name, version = stem[:-10].rsplit('-', 1)
            elif stem.endswith('.egg-info') and '-' in stem[:-9]:
                name, version = stem[:-9].rsplit('-', 1)
            else:
                raise RuntimeError('unrecoverable package metadata')
            if not valid_name(name) or not valid_version(version):
                raise RuntimeError('invalid package identity')
        deps = None
        try:
            if not trusted_headers:
                raise ValueError('dependency metadata unavailable')
            deps = []
            for requirement in headers.get_all('Requires-Dist', []):
                match = re.match(r'^\s*([A-Za-z0-9][A-Za-z0-9._-]*)', requirement)
                if not match:
                    raise ValueError('invalid requirement')
                deps.append(re.sub(r'[-_.]+', '-', match.group(1)).lower())
        except (OSError, ValueError, UnicodeError):
            deps = None
        records.append(dict(name=name, version=version, path=os.path.dirname(directory), dependencies=deps))
    if scope_stamp() != initial_stamp:
        raise RuntimeError('scope changed during scan')
    print(json.dumps(dict(root=root, interpreter=sys.executable, user=str(os.getuid()), version=platform.python_version(), platform=('macOS' if platform.system() == 'Darwin' else platform.system())+'/'+platform.machine(), packages=records)))
    """#
}
