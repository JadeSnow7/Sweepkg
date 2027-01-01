import Foundation
import SweepPkgCore
@testable import SweepPkgCLI
import XCTest

final class TargetCommandTests: XCTestCase {
    func testConflictingOptionsFailBeforeAnyRuntimeAccess() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        for args in [
            ["compare", "--role", "tests"],
            ["compare", "missing", "missing", "--role", " "],
            ["compare", "a", "b", "c", "d", "--role", "tests"],
            ["targets", "inspect", "unknown:sample"],
            ["targets", "list", "--kind", "unknown"],
            ["targets", "register", "vm:sample", "--apply"],
            ["targets", "register", "image:sample"],
            ["targets", "register", "image:sample", "--apply", "--docker-host", "unix:///tmp/docker.sock"],
            ["list", "--target", "image:sample", "--venv", "/tmp/venv", "--allow-exec"],
            ["list", "--venv", "/tmp/venv"],
            ["list", "--target", "docker:test", "--venv", "/tmp/venv", "--current-env-only"],
            ["snapshot", "save", "a", "--target", "host", "--venv", "/tmp/venv", "--no-deps"],
            ["list", "--target", "host", "--venv", "relative"],
            ["list", "--target", "host", "--venv", "/tmp/venv", "--docker-host", "unix:///tmp/docker.sock"]
        ] {
            let result = try cli.run(args)
            XCTAssertEqual(result.status, 2, "\(args): \(result.stderr)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }
    func testStrictRejectsDependencyGapWithoutChangingInventoryCompleteness() {
        var selection = ProviderOptions()
        selection.strict = true
        let target = TargetIdentity(kind: "host", id: "host", name: "host", platform: "Linux/arm64", dependenciesComplete: false)
        let snapshot = SnapshotDocument(scope: ["pip"], providers: [], target: target)
        XCTAssertThrowsError(try TargetOptions().enforceStrict(snapshot, selection: selection))
    }
    func testTargetListingJSONPreservesFailuresAndCandidates() throws {
        let failure = try JSONDecoder().decode(TargetListingFailure.self, from: Data(#"{"name":"lost","reason":"ambiguous","candidates":["one","two"]}"#.utf8))
        let target = TargetIdentity(kind: "docker", id: "fixture", name: "sample", platform: "Linux/arm64")
        let data = try SweepPkgJSON.encode(TargetsDocument(kind: "targets", targets: [target], failures: [failure]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let targets = try XCTUnwrap(object["targets"] as? [[String: Any]])
        let failures = try XCTUnwrap(object["failures"] as? [[String: Any]])
        XCTAssertEqual(targets.first?["name"] as? String, "sample")
        XCTAssertEqual(failures.first?["name"] as? String, "lost")
        XCTAssertEqual(failures.first?["candidates"] as? [String], ["one", "two"])
    }
    func testRegistrationJSONDistinguishesPreviewFromApply() throws {
        let target = TargetIdentity(kind: "docker", id: "fixture", name: "sample", platform: "Linux/arm64")
        for applied in [false, true] {
            let data = try SweepPkgJSON.encode(TargetsDocument(kind: "target_registration", targets: [target], applied: applied))
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(object["applied"] as? Bool, applied)
        }
        let data = try SweepPkgJSON.encode(TargetsDocument(kind: "target_inspect", targets: [target]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(object["applied"])
    }
    func testTargetSnapshotConsumersRejectHostPathInterpretation() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let snapshot = SnapshotDocument(scope: ["pip"], providers: [ProviderScanRecord(PackageScanResult(providerID: "pip", displayName: "pip", status: .failed("denied"), packages: []))], target: .init(kind: "docker", id: "container", name: "sample", platform: "linux/arm64"))
        try SnapshotStore.save(snapshot, to: cli.directory.appendingPathComponent("target.json"))
        XCTAssertEqual(try cli.run(["doctor", "--snapshot", "target.json"]).status, 2)
        XCTAssertEqual(try cli.run(["graph", "--diff", "target.json", "target.json"]).status, 2)
        let compare = try cli.run(["compare", "target.json", "target.json", "--role", "tests", "--json"]).jsonObject()
        XCTAssertEqual(compare["kind"] as? String, "environment_comparison")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }
    func testOfflineRoleComparisonPreservesMissingVersionAndCoverageEvidence() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        func save(_ name: String, path: String, version: String, extra: Bool = false, failed: Bool = false) throws -> String {
            var packages = [Package(name: "shared_pkg", version: version, providerID: "pip", environmentId: path)]
            if extra { packages.append(Package(name: "host-only", version: "1", providerID: "pip", environmentId: path)) }
            let status: PackageScanResult.Status = failed ? .failed("fixture permission denied") : .ok
            let env = EnvironmentScanResult(id: path, label: "tests", kind: .venv, executablePath: path + "/bin/python", rootPath: path, status: status, packages: packages)
            let target = TargetIdentity(kind: name == "host" ? "host" : name == "docker" ? "docker" : "vm", id: name, name: name, platform: "linux/arm64", verified: false, interpreterVersion: "3.12")
            let snapshot = SnapshotDocument(scope: ["pip"], providers: [.init(PackageScanResult(providerID: "pip", displayName: "pip", status: status, packages: packages, environments: [env]))], target: target)
            let file = name + ".json"
            try SnapshotStore.save(snapshot, to: cli.directory.appendingPathComponent(file))
            return file
        }
        let host = try save("host", path: "/project/.venv", version: "1", extra: true)
        let docker = try save("docker", path: "/opt/venv", version: "2")
        let vm = try save("vm", path: "/srv/venv", version: "3", failed: true)
        // Reject every runtime request: comparisons must use only saved file evidence.
        for name in ["docker", "limactl"] {
            try """
                #!/bin/sh
                printf '%s\\n' attempted >> '\(cli.calls.path)'
                exit 99
                """.write(to: cli.directory.appendingPathComponent(name), atomically: false, encoding: .utf8)
        }
        for files in [[host, docker], [host, docker, vm]] {
            let document = try cli.run(["compare"] + files + ["--role", "project-tests", "--json"]).jsonObject()
            XCTAssertEqual(document["schemaVersion"] as? Int, 2)
            XCTAssertEqual(document["role"] as? String, "project-tests")
            let pairs = try XCTUnwrap(document["pairs"] as? [[String: Any]])
            XCTAssertEqual(pairs.count, files.count == 2 ? 1 : 3)
            let differences = try XCTUnwrap(pairs[0]["differences"] as? [[String: Any]])
            XCTAssertTrue(differences.contains { $0["category"] as? String == "version" && $0["name"] as? String == "shared-pkg" })
            XCTAssertTrue(differences.contains { $0["category"] as? String == "unique" && $0["name"] as? String == "host-only" })
            XCTAssertTrue(differences.contains { $0["category"] as? String == "path" })
            for pair in pairs.dropFirst() {
                XCTAssertFalse(try XCTUnwrap(pair["incomparable"] as? [String]).isEmpty)
                XCTAssertTrue(try XCTUnwrap(pair["differences"] as? [[String: Any]]).isEmpty)
            }
        }
        // Legacy host snapshots remain readable without target identity metadata.
        let hostData = try Data(contentsOf: cli.directory.appendingPathComponent(host))
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: hostData) as? [String: Any])
        legacy.removeValue(forKey: "target")
        legacy["kind"] = "snapshot"
        for version in [1, 2] {
            var document = legacy
            document["schemaVersion"] = version
            var providers = try XCTUnwrap(document["providers"] as? [[String: Any]])
            providers[0]["executablePath"] = "/project/.venv/bin/python"
            if version == 1 {
                providers[0].removeValue(forKey: "environments")
                let packages = try XCTUnwrap(providers[0]["packages"] as? [[String: Any]])
                providers[0]["packages"] = packages.map { record in
                    var package = record
                    for key in ["environmentId", "fingerprint", "instanceId"] { package.removeValue(forKey: key) }
                    return package
                }
            }
            document["providers"] = providers
            try JSONSerialization.data(withJSONObject: document).write(to: cli.directory.appendingPathComponent("legacy-v\(version).json"))
        }
        let compatible = try cli.run(["snapshot", "diff", "legacy-v1.json", "legacy-v2.json", "--json"]).jsonObject()
        XCTAssertTrue(try XCTUnwrap(compatible["changes"] as? [[String: Any]]).isEmpty)
        XCTAssertTrue(try XCTUnwrap(compatible["incomparable"] as? [[String: Any]]).isEmpty)
        XCTAssertEqual(try cli.run(["compare", host, docker, "--json"]).status, 2)
        let diff = try cli.run(["snapshot", "diff", docker, docker, "--json"]).jsonObject()
        XCTAssertTrue(try XCTUnwrap(diff["changes"] as? [[String: Any]]).isEmpty)
        XCTAssertFalse(try XCTUnwrap(diff["incomparable"] as? [[String: Any]]).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
    }

    func testMetadataAuthorizationAndStoppedTargetNeverExecuteOrFallback() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let endpoint = "unix://" + cli.directory.appendingPathComponent("never-opened.sock").path
        let inspect = cli.directory.appendingPathComponent("container.json")
        let nativeID = String(repeating: "a", count: 64)
        func writeContainer(_ state: String) throws {
            try JSONSerialization.data(withJSONObject: [["Id": nativeID, "Name": "/sample", "Platform": "linux", "Architecture": "arm64", "Config": ["User": "1000"], "State": ["Status": state, "StartedAt": "fixture-session"], "Mounts": []]]).write(to: inspect)
        }
        try writeContainer("running")
        // The production runner deliberately strips test environment variables.
        let docker = cli.directory.appendingPathComponent("docker")
        try """
            #!/bin/sh
            printf '%s\\n' "$*" >> '\(cli.calls.path)'
            [ "$#" -eq 7 ] && [ "$1" = '--host' ] && [ "$2" = '\(endpoint)' ] &&
                [ "$3" = 'container' ] && [ "$4" = 'inspect' ] && [ "$5" = '--format' ] && [ "$7" = 'sample' ] || exit 99
            /bin/cat '\(inspect.path)'
            """.write(to: docker, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: docker.path)
        for args in [["targets", "inspect", "docker:sample", "--json"],
                     ["list", "--target", "docker:sample", "--venv", "/opt/venv", "--docker-host", endpoint, "--json"]] {
            XCTAssertEqual(try cli.run(args).status, 2)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        let metadata = try cli.run(["targets", "inspect", "docker:sample", "--docker-host", endpoint, "--json"]).jsonObject()
        let targets = try XCTUnwrap(metadata["targets"] as? [[String: Any]])
        XCTAssertEqual(targets.first?["state"] as? String, "running")
        XCTAssertEqual(targets.first?["verified"] as? Bool, false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
        try writeContainer("exited")
        let stopped = try cli.run(["list", "--target", "docker:sample", "--venv", "/opt/venv", "--allow-exec", "--docker-host", endpoint, "--json"])
        XCTAssertEqual(stopped.status, 1)
        XCTAssertTrue(stopped.stderr.contains("not running"), stopped.stderr)
        let calls = try String(contentsOf: cli.calls, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.allSatisfy { $0.hasPrefix("--host " + endpoint + " container inspect --format ") && $0.hasSuffix(" sample") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
    }

}
