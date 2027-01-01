import Foundation
import Testing

@testable import SweepPkgCore

private actor TargetFixtureRunner: CommandRunning {
  var calls: [[String]] = []
  var results: [CommandResult]
  init(_ outputs: [String]) { results = outputs.map { Self.result($0) } }
  init(results: [CommandResult]) { self.results = results }
  static func result(_ value: String, truncated: Bool = false) -> CommandResult {
    CommandResult(
      exitCode: 0, terminationStatus: 0, stdout: Data(value.utf8), stderr: Data(),
      stdoutTruncated: truncated, stderrTruncated: false, outputMayBeIncomplete: false,
      reason: .exit)
  }
  func run(executable: String, arguments: [String], environment: [String: String]) async
    -> CommandResult
  {
    calls.append([executable] + arguments)
    #expect(Set(environment.keys).isSubset(of: ["LC_ALL", "PATH", "HOME"]))
    return results.removeFirst()
  }
}

struct TargetRuntimeTests {
  private let container =
    #"[{"Id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","Platform":"linux","Architecture":"arm64","Name":"/dev","Config":{"User":"1000"},"State":{"Status":"running","StartedAt":"boot1"},"Mounts":[]}]"#
  private let inventory =
    #"{"root":"/opt/venv","interpreter":"/opt/venv/bin/python","user":"1000","packages":[{"name":"my_pkg","version":"1","path":"/opt/venv/lib","dependencies":["other"]}]}"#
  private let endpoint = "unix:///tmp/test-docker.sock"

  @Test func noImplicitConnectionOrExecution() async throws {
    let runner = TargetFixtureRunner([])
    let runtime = TargetRuntime(runner: runner)
    _ = try await runtime.inspect(target: "host")
    await #expect(throws: TargetRuntimeError.localEndpointRequired) {
      try await runtime.inspect(target: "docker:dev")
    }
    await #expect(throws: TargetRuntimeError.executionNotAuthorized) {
      try await runtime.scan(target: "docker:dev", venv: "/opt/venv", allowExec: false)
    }
    #expect(await runner.calls.isEmpty)
  }

  @Test func registeredIdentitySurvivesRenameNotReplacement() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("targets.json")
    let renamed = container.replacingOccurrences(of: "/dev", with: "/renamed")
    let replacement = container.replacingOccurrences(
      of: String(repeating: "a", count: 64), with: String(repeating: "b", count: 64))
    let runner = TargetFixtureRunner([container, container, renamed, replacement])
    let runtime = TargetRuntime(runner: runner, registryURL: url)
    #expect(try await !runtime.register(target: "docker:dev", dockerHost: endpoint).verified)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    #expect(
      try await runtime.register(target: "docker:dev", dockerHost: endpoint, apply: true).verified)
    #expect(try await runtime.inspect(target: "docker:renamed", dockerHost: endpoint).verified)
    #expect(try await !runtime.inspect(target: "docker:dev", dockerHost: endpoint).verified)
  }

  @Test func targetScopedPackagesAndDependencies() async throws {
    let runner = TargetFixtureRunner([container, inventory, container])
    let result = try await TargetRuntime(runner: runner).scan(
      target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(result.providers[0].complete)
    #expect(result.providers[0].packages[0].name == "my-pkg")
    #expect(result.providers[0].packages[0].dependencies == ["other"])
    let calls = await runner.calls
    #expect(calls[1].contains("-I"))
    #expect(calls[1].contains("-B"))
    #expect(!calls.flatMap { $0 }.contains("start"))
  }

  @Test func restartRejectsBatch() async throws {
    let runner = TargetFixtureRunner([
      container, inventory, container.replacingOccurrences(of: "boot1", with: "boot2"),
    ])
    await #expect(throws: TargetRuntimeError.changedDuringScan) {
      try await TargetRuntime(runner: runner).scan(
        target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    }
  }

  @Test func truncatedOutputCannotBecomeEmptyInventory() async throws {
    let runner = TargetFixtureRunner(results: [
      .init(
        exitCode: 0, terminationStatus: 0, stdout: Data(container.utf8), stderr: Data(),
        stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: false, reason: .exit),
      TargetFixtureRunner.result("[]", truncated: true),
    ])
    let result = try await TargetRuntime(runner: runner).scan(
      target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(result.providers[0].status == .failed)
    #expect(!result.providers[0].complete)
  }

  @Test func missingDependenciesRemainUnknown() async throws {
    let runner = TargetFixtureRunner([
      container, inventory.replacingOccurrences(of: "[\"other\"]", with: "null"), container,
    ])
    let result = try await TargetRuntime(runner: runner).scan(
      target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(result.providers[0].complete)
    #expect(result.target.dependenciesComplete == false)
    #expect(result.providers[0].packages.count == 1)
    #expect(result.providers[0].packages[0].dependencies == nil)
  }
  @Test func localMetadataRecoveryAndNoPthExecution() async throws {
    let python = try #require(ToolLocator.find("python3"))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let runner = ProcessRunner(config: .testing)
    let versionResult = await runner.run(
      executable: python.path,
      arguments: [
        "-I", "-S", "-c",
        "import sys; print(str(sys.version_info.major)+'.'+str(sys.version_info.minor))",
      ])
    let version = String(decoding: versionResult.stdout, as: UTF8.self).trimmingCharacters(
      in: .whitespacesAndNewlines)
    let site = root.appendingPathComponent("lib/python" + version + "/site-packages")
    try FileManager.default.createDirectory(
      at: site.appendingPathComponent("broken_pkg-1.0.dist-info"), withIntermediateDirectories: true
    )
    try Data("import sys; raise RuntimeError('pth executed')".utf8).write(
      to: site.appendingPathComponent("hostile.pth"))
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: outside) }
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let sentinel = outside.appendingPathComponent("METADATA")
    try Data("Name: forbidden_sentinel\nVersion: 9.9\nRequires-Dist: secret_dependency\n".utf8)
      .write(to: sentinel)
    let linked = site.appendingPathComponent("linked_pkg-2.0.dist-info")
    try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: linked.appendingPathComponent("METADATA"), withDestinationURL: sentinel)
    try FileManager.default.createSymbolicLink(
      at: site.appendingPathComponent("linked_dir-3.0.dist-info"), withDestinationURL: outside)
    let missingHeader = site.appendingPathComponent("missing_header-4.0.dist-info")
    try FileManager.default.createDirectory(at: missingHeader, withIntermediateDirectories: true)
    try Data("Name: missing_header\n".utf8).write(
      to: missingHeader.appendingPathComponent("METADATA"))
    let unsafeVersion = site.appendingPathComponent("unsafe_header-5.0.dist-info")
    try FileManager.default.createDirectory(at: unsafeVersion, withIntermediateDirectories: true)
    try Data("Name: unsafe_header\nVersion: https://user:credential@example.test/\n".utf8).write(
      to: unsafeVersion.appendingPathComponent("METADATA"))
    try Data("home = /usr/bin".utf8).write(to: root.appendingPathComponent("pyvenv.cfg"))
    let output = await runner.run(
      executable: python.path,
      arguments: ["-I", "-S", "-B", "-c", TargetRuntime.pythonInventory, root.path])
    #expect(output.exitCode == 0)
    let object = try #require(JSONSerialization.jsonObject(with: output.stdout) as? [String: Any])
    let packages = try #require(object["packages"] as? [[String: Any]])
    #expect(packages.count == 5)
    #expect(
      Set(packages.compactMap { $0["name"] as? String }) == [
        "broken_pkg", "linked_pkg", "linked_dir", "missing_header", "unsafe_header",
      ])
    #expect(packages.allSatisfy { $0["dependencies"] is NSNull })
    #expect(!String(decoding: output.stdout, as: UTF8.self).contains("credential"))
    #expect(!String(decoding: output.stdout, as: UTF8.self).contains("forbidden_sentinel"))
  }

  @Test func limaAgentForwardingIsRejectedWithoutExecution() async throws {
    let runner = TargetFixtureRunner([
      #"{"name":"dev","dir":"/tmp/lima/dev","status":"Running","os":"Linux","arch":"aarch64","config":{"os":"Linux","ssh":{"forwardAgent":true},"mounts":[],"user":{"name":"user"}}}"#
    ])
    await #expect(throws: TargetRuntimeError.forwardingRestricted) {
      try await TargetRuntime(runner: runner).scan(
        target: "vm:dev", venv: "/opt/venv", allowExec: true)
    }
    #expect(await runner.calls.count == 1)
  }

  @Test func imageReferencesAreExactAndNeverExecuted() async throws {
    let runner = TargetFixtureRunner([
      #"[{"Id":"sha256:image","Os":"linux","Architecture":"arm64","RepoTags":["sample:latest"],"RepoDigests":[]}]"#,
      String(repeating: "d", count: 64) + "\n" + String(repeating: "e", count: 64) + "\n",
      #"[{"Id":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","Image":"sha256:image"}]"#,
      #"[{"Id":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee","Image":"sha256:child"}]"#,
    ])
    let identity = try await TargetRuntime(runner: runner).inspect(
      target: "image:sample:latest", dockerHost: endpoint)
    #expect(identity.references == [String(repeating: "d", count: 64)])
    #expect(identity.tags == ["sample:latest"])
    #expect(
      await runner.calls.allSatisfy {
        !$0.contains("exec") && !$0.contains("pull") && !$0.contains("run")
      })
  }

  @Test func imagePlatformsRequireSelection() async throws {
    let runner = TargetFixtureRunner([
      #"[{"Id":"sha256:index","Manifests":[{"platform":{"os":"linux","architecture":"arm64"}},{"platform":{"os":"linux","architecture":"amd64"}}]}]"#
    ])
    await #expect(throws: TargetRuntimeError.ambiguous(["linux/amd64", "linux/arm64"])) {
      try await TargetRuntime(runner: runner).inspect(target: "image:sample", dockerHost: endpoint)
    }
  }

  @Test func weakIdentityCannotBeRegistered() async throws {
    let runner = TargetFixtureRunner([])
    await #expect(throws: TargetRuntimeError.invalidRequest) {
      try await TargetRuntime(runner: runner).register(target: "host", apply: true)
    }
    #expect(await runner.calls.isEmpty)
  }

  @Test func executionCapabilityRequiresSessionAndMountEvidence() async throws {
    let stopped = container.replacingOccurrences(of: "running", with: "exited")
    let noMounts = container.replacingOccurrences(of: ",\"Mounts\":[]", with: "")
    let noSession = container.replacingOccurrences(of: "boot1", with: "")
    for output in [stopped, noMounts, noSession] {
      let identity = try await TargetRuntime(runner: TargetFixtureRunner([output])).inspect(
        target: "docker:dev", dockerHost: endpoint)
      #expect(!identity.allowsGuestExecution)
      #expect(!identity.executionAuthorized)
      #expect(!identity.accessLimitations.isEmpty)
    }
    let shortID = container.replacingOccurrences(
      of: String(repeating: "a", count: 64), with: "abcd")
    await #expect(throws: TargetRuntimeError.malformedOutput) {
      try await TargetRuntime(runner: TargetFixtureRunner([shortID])).inspect(
        target: "docker:dev", dockerHost: endpoint)
    }
  }

  @Test func unknownImagePlatformIsIncompleteAndNonExecutable() async throws {
    let runner = TargetFixtureRunner([#"[{"Id":"sha256:image"}]"#, ""])
    let identity = try await TargetRuntime(runner: runner).inspect(
      target: "image:sample", dockerHost: endpoint)
    #expect(identity.platform == "unknown/unknown")
    #expect(!identity.metadataComplete)
    #expect(!identity.allowsGuestExecution)
    #expect(!identity.executionAuthorized)
  }

  @Test func normalizedNamesAndTargetFingerprintsArePresent() async throws {
    let fixture = inventory.replacingOccurrences(of: "my_pkg", with: "My._--Pkg")
    let runner = TargetFixtureRunner([container, fixture, container])
    let result = try await TargetRuntime(runner: runner).scan(
      target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(result.providers.first?.packages.first?.name == "my-pkg")
    #expect(result.providers.first?.packages.first?.fingerprint != nil)
    #expect(result.target.dependenciesComplete == true)
    #expect(result.target.executionAuthorized)
  }

  @Test func successfulCollectionResolvesUnknownContainerPlatform() async throws {
    let unknown = container.replacingOccurrences(of: ",\"Architecture\":\"arm64\"", with: "")
    let fixture = inventory.replacingOccurrences(
      of: "\"user\":\"1000\"", with: "\"user\":\"1000\",\"platform\":\"Linux/aarch64\"")
    let result = try await TargetRuntime(runner: TargetFixtureRunner([unknown, fixture, unknown]))
      .scan(
        target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(result.target.metadataComplete)
    #expect(!result.target.accessLimitations.contains("platform_not_probed"))
  }

  @Test func failedCollectionDoesNotClaimVerifiedUser() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let emptyUser = container.replacingOccurrences(of: "\"User\":\"1000\"", with: "\"User\":\"\"")
    let runner = TargetFixtureRunner(results: [
      TargetFixtureRunner.result(emptyUser), TargetFixtureRunner.result(emptyUser),
      TargetFixtureRunner.result("[]", truncated: true),
    ])
    let runtime = TargetRuntime(
      runner: runner, registryURL: folder.appendingPathComponent("targets.json"))
    _ = try await runtime.register(target: "docker:dev", dockerHost: endpoint, apply: true)
    let result = try await runtime.scan(
      target: "docker:dev", venv: "/opt/venv", allowExec: true, dockerHost: endpoint)
    #expect(!result.target.verified)
    #expect(result.providers.first?.status == .failed)
  }

  @Test func listingPreservesSuccessAndRejectsUntrustedIdentifiers() async throws {
    let id = String(repeating: "a", count: 64)
    let missing = String(repeating: "b", count: 64)
    let runner = TargetFixtureRunner([
      id + "\n" + missing + "\n--help\n", container, "[]",
    ])
    let result = try await TargetRuntime(runner: runner).list(kind: "docker", dockerHost: endpoint)
    #expect(result.targets.count == 1)
    #expect(result.targets.first?.nativeID == id)
    #expect(result.failures.count == 2)
    #expect(
      result.failures.contains { $0.name == "--help" && $0.reason == "invalid_runtime_identifier" })
    #expect(await runner.calls.count == 3)
  }

  @Test func listingRetainsImagePlatformCandidates() async throws {
    let id = "sha256:" + String(repeating: "a", count: 64)
    let runner = TargetFixtureRunner([
      id + "\n",
      #"[{"Id":"sha256:index","Manifests":[{"platform":{"os":"linux","architecture":"arm64"}},{"platform":{"os":"linux","architecture":"amd64"}}]}]"#,
    ])
    let result = try await TargetRuntime(runner: runner).list(kind: "image", dockerHost: endpoint)
    #expect(result.targets.isEmpty)
    #expect(result.failures.first?.reason == "ambiguous_target")
    #expect(result.failures.first?.candidates == ["linux/amd64", "linux/arm64"])
  }

  @Test func nonContainerInspectionIgnoresDockerRegistry() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data("invalid registry".utf8).write(to: file)
    let runtime = TargetRuntime(
      runner: TargetFixtureRunner([
        #"{"name":"dev","dir":"/tmp/lima/dev","status":"Stopped","config":{}}"#,
        #"[{"Id":"sha256:image"}]"#, "",
      ]), registryURL: file)
    #expect(try await !runtime.inspect(target: "host").verified)
    #expect(try await !runtime.inspect(target: "vm:dev").verified)
    #expect(try await !runtime.inspect(target: "image:sample", dockerHost: endpoint).verified)
  }

}
