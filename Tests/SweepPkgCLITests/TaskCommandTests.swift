import Foundation
import XCTest
@testable import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class TaskCommandTests: XCTestCase {
    private func fixture(teardown: Bool = true) throws -> (CLIFixture, Process, Pipe) {
        let cli = try CLIFixture()
        for name in ["project", "evidence"] { try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent(name), withIntermediateDirectories: false) }
        try Data("{}".utf8).write(to: cli.directory.appendingPathComponent("project/package.json"))
        let child = Process(), input = Pipe()
        let waitScript = cli.directory.appendingPathComponent("controlled-wait.py")
        // Keep the observed PID alive until this fixture closes its pipe. A large Linux
        // debug scan can exceed 15 seconds; elapsed time is not an assertion in this test.
        try Data("import sys\nsys.exit(0 if sys.stdin.buffer.read(1) == b'' else 91)\n".utf8).write(to: waitScript)
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", waitScript.path]
        child.currentDirectoryURL = cli.directory.appendingPathComponent("project")
        child.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path, "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path, "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path]
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let directory = cli.directory
        if teardown { addTeardownBlock { try input.fileHandleForWriting.close(); child.waitUntilExit(); XCTAssertEqual(child.terminationStatus, 0, "Controlled wait child did not observe EOF"); try FileManager.default.removeItem(at: directory) } }
        return (cli, child, input)
    }

    func testBeginInspectFinishPreservesIndependentEvidence() throws {
        let (cli, child, _) = try fixture()
        let args = ["task", "begin", "--project", "project", "--id", "one", "--pid", String(child.processIdentifier), "--budget-bytes", "1", "--out", "evidence/base.json", "--json"]
        let begin = try cli.run(args).jsonObject()
        XCTAssertEqual(begin["kind"] as? String, "task_baseline")
        let baseline = cli.directory.appendingPathComponent("evidence/base.json")
        let original = try Data(contentsOf: baseline)
        let permissions = try FileManager.default.attributesOfItem(atPath: baseline.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        XCTAssertEqual(try cli.run(args).status, 1)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("project/dist"), withIntermediateDirectories: false)
        try Data(repeating: 65, count: 16_384).write(to: cli.directory.appendingPathComponent("project/dist/output"))
        let inspected = try cli.run(["task", "inspect", "evidence/base.json", "--json"]).jsonObject()
        XCTAssertEqual(inspected["kind"] as? String, "task_inspection")
        let changes = try XCTUnwrap(inspected["changes"] as? [[String: Any]])
        XCTAssertTrue(changes.contains { $0["category"] as? String == "artifact" && $0["attribution"] as? String == "observed_during_task" })
        XCTAssertEqual((inspected["budget"] as? [String: Any])?["status"] as? String, "exceeded")
        let finish = ["task", "finish", "evidence/base.json", "--out", "evidence/report.json", "--summary", "--json"]
        let summary = try cli.run(finish).jsonObject()
        XCTAssertNil(summary["changes"])
        XCTAssertTrue((summary["nextQuery"] as? [String])?.contains("inspect") == true)
        let report = try JSONSerialization.jsonObject(with: Data(contentsOf: cli.directory.appendingPathComponent("evidence/report.json"))) as? [String: Any]
        XCTAssertNotNil(report?["changes"])
        XCTAssertEqual(try cli.run(finish).status, 1)
        XCTAssertEqual(try Data(contentsOf: baseline), original)
        XCTAssertTrue(try cli.run(["task", "inspect", "evidence/base.json"]).stdout.contains("Task one"))
    }
    private func begin(_ cli: CLIFixture, _ child: Process, id: String = "one", file: String = "base.json", extra: [String] = []) throws -> [String: Any] {
        XCTAssertTrue(child.isRunning)
        let doc = try cli.run(["task", "begin", "--project", "project", "--id", id, "--pid", String(child.processIdentifier), "--out", "evidence/" + file, "--json"] + extra).jsonObject()
        XCTAssertTrue(child.isRunning)
        return doc
    }
    private func rows(_ doc: [String: Any], _ key: String) -> [[String: Any]] { doc[key] as? [[String: Any]] ?? [] }
    private func write(_ data: Data, _ path: String, _ cli: CLIFixture) throws {
        let url = cli.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    private func hash(_ data: Data) -> String { SHA256Hasher.hash(data).map { String(format: "%02x", $0) }.joined() }

    func testConcurrentBaselinesRemainIndependentAndReceiptOnlyConfirmsExactChange() throws {
        let (cli, child, _) = try fixture()
        _ = try begin(cli, child)
        _ = try begin(cli, child, id: "two", file: "two.json")
        try write(Data(repeating: 1, count: 8192), "project/dist/a", cli)
        try write(Data(repeating: 2, count: 8192), "project/dist/b", cli)
        let inspect = ["task", "inspect", "evidence/base.json", "--json"]
        let observed = try cli.run(inspect).jsonObject()
        let changes = rows(observed, "changes")
        let exact = try XCTUnwrap(changes.first { ($0["id"] as? String)?.hasSuffix("/dist/a") == true })
        let item = try XCTUnwrap(exact["after"] as? [String: Any])
        let baselineData = try Data(contentsOf: cli.directory.appendingPathComponent("evidence/base.json"))
        var receipt: [String: Any] = ["schemaVersion": 2, "kind": "task_controller_receipt", "taskID": "one", "target": "host",
            "baselineSHA256": hash(baselineData), "operation": "create", "result": "succeeded",
            "observedAt": try XCTUnwrap((observed["current"] as? [String: Any])?["observedAt"]),
            "changeID": try XCTUnwrap(exact["id"]), "afterFingerprint": try XCTUnwrap(item["fingerprint"])]
        func save(_ value: [String: Any]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            try write(data, "evidence/receipt.json", cli)
            return hash(data)
        }
        let pin = try save(receipt)
        let confirmed = try cli.run(inspect + ["--receipt", "evidence/receipt.json", "--receipt-sha256", pin]).jsonObject()
        XCTAssertEqual(rows(confirmed, "changes").filter { $0["attribution"] as? String == "confirmed" }.count, 1)
        let query = try XCTUnwrap(confirmed["nextQuery"] as? [String])
        let reproduced = try cli.run(Array(query.dropFirst())).jsonObject()
        XCTAssertEqual(reproduced["summary"] as? NSDictionary, confirmed["summary"] as? NSDictionary)
        XCTAssertEqual(rows(confirmed, "changes").first { $0["id"] as? String == exact["id"] as? String }?["attribution"] as? String, "confirmed")
        let second = try cli.run(["task", "inspect", "evidence/two.json", "--receipt", "evidence/receipt.json", "--receipt-sha256", pin, "--json"]).jsonObject()
        XCTAssertFalse(rows(second, "changes").contains { $0["attribution"] as? String == "confirmed" })
        XCTAssertFalse(rows(try cli.run(inspect + ["--receipt", "evidence/receipt.json"]).jsonObject(), "changes").contains { $0["attribution"] as? String == "confirmed" })
        for (key, value) in [("taskID", "wrong"), ("result", "failed"), ("observedAt", "2000-01-01T00:00:00Z"), ("baselineSHA256", String(repeating: "0", count: 64)), ("afterFingerprint", String(repeating: "0", count: 64)), ("operation", "install")] {
            var invalid = receipt; invalid[key] = value
            let invalidData = try JSONSerialization.data(withJSONObject: invalid, options: [.sortedKeys])
            let invalidPath = "evidence/invalid-" + key + ".json"
            try write(invalidData, invalidPath, cli)
            let report = try cli.run(inspect + ["--receipt", invalidPath, "--receipt-sha256", hash(invalidData)]).jsonObject()
            XCTAssertFalse(rows(report, "changes").contains { $0["attribution"] as? String == "confirmed" }, key)
        }
        receipt["taskID"] = "wrong"
        _ = try save(receipt)
        XCTAssertFalse(rows(try cli.run(inspect + ["--receipt", "evidence/receipt.json", "--receipt-sha256", pin]).jsonObject(), "changes").contains { $0["attribution"] as? String == "confirmed" })
        XCTAssertEqual(try Data(contentsOf: cli.directory.appendingPathComponent("evidence/base.json")), baselineData)
    }

    func testRejectsUnsafeOutputCorruptionAndHalfEvidenceBeforeCollection() throws {
        let (cli, child, _) = try fixture()
        _ = try begin(cli, child)
        let original = try Data(contentsOf: cli.directory.appendingPathComponent("evidence/base.json"))
        let beginArgs = ["task", "begin", "--project", "project", "--id", "one", "--pid", String(child.processIdentifier)]
        XCTAssertEqual(try cli.run(beginArgs + ["--out", "project/unsafe.json"]).status, 1)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("alias").path, withDestinationPath: "project")
        XCTAssertEqual(try cli.run(beginArgs + ["--out", "alias/unsafe.json"]).status, 1)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("evidence/link.json").path, withDestinationPath: "base.json")
        XCTAssertEqual(try cli.run(beginArgs + ["--out", "evidence/link.json"]).status, 1)
        for extra in [["--before-snapshot", "not-read"], ["--after-snapshot", "not-read"], ["--receipt-sha256", "bad"]] {
            XCTAssertEqual(try cli.run(["task", "inspect", "evidence/base.json"] + extra).status, 2)
        }
        for budget in ["0", "-1", "18446744073709551615"] {
            XCTAssertEqual(try cli.run(beginArgs + ["--out", "evidence/unused.json", "--budget-bytes", budget]).status, 2)
        }
        let partial = try cli.run(["task", "inspect", "evidence/base.json", "--strict", "--json"])
        XCTAssertEqual(partial.status, 1)
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(partial.stdout.utf8)) as? [String: Any])?["coverage"] as? String, "partial")
        XCTAssertEqual(partial.stderr, "")
        for corrupt in [Data("{\"taskID\":\"private-token\",\"taskID\":\"duplicate\"}".utf8), Data(original.dropLast(10))] {
            try write(corrupt, "evidence/corrupt.json", cli)
            let result = try cli.run(["task", "inspect", "evidence/corrupt.json", "--json"])
            XCTAssertEqual(result.status, 1)
            XCTAssertFalse((result.stdout + result.stderr).contains("private-token"))
        }
        let help = try cli.run(["task", "finish", "--help"])
        XCTAssertTrue(help.stdout.contains("--receipt-sha256"))
        XCTAssertEqual(try Data(contentsOf: cli.directory.appendingPathComponent("evidence/base.json")), original)
    }

    func testReplacedProjectIdentityIsIncomparableWithoutScanningReplacement() throws {
        let (cli, child, _) = try fixture()
        _ = try begin(cli, child)
        try FileManager.default.moveItem(at: cli.directory.appendingPathComponent("project"), to: cli.directory.appendingPathComponent("original"))
        try write(Data("{}".utf8), "project/package.json", cli)
        try write(Data("must remain unobserved".utf8), "project/dist/replacement-secret", cli)
        let result = try cli.run(["task", "inspect", "evidence/base.json", "--json"])
        XCTAssertEqual(result.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(doc["comparability"] as? String, "incomparable")
        XCTAssertEqual(rows(doc, "changes").count, 0)
        XCTAssertFalse(result.stdout.contains("replacement-secret"))
        XCTAssertEqual(try cli.run(["task", "finish", "evidence/base.json", "--out", "original/report.json", "--json"]).status, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("original/report.json").path))
    }

    func testSnapshotsRequirePairedProjectEnvironmentContinuityAndBothSuccessfulLayers() throws {
        let (cli, child, _) = try fixture()
        try write(Data("version = 3.12.4".utf8), "project/.venv/pyvenv.cfg", cli)
        try write(Data("#!/bin/sh\nexit 99".utf8), "project/.venv/bin/python3", cli)
        try write(Data("Name: base\nVersion: 1\n".utf8), "project/.venv/lib/python3.12/site-packages/base-1.dist-info/METADATA", cli)
        try write(Data(), "project/.venv/lib/python3.12/site-packages/base-1.dist-info/RECORD", cli)
        _ = try begin(cli, child)
        let root = cli.directory.appendingPathComponent("project/.venv").resolvingSymlinksInPath().path
        let host = try JSONSerialization.jsonObject(with: SweepPkgJSON.encode(HostInfo.current()))
        let env: [String: Any] = ["id": "venv:test", "label": "test", "kind": "venv", "rootPath": root,
            "executablePath": root + "/bin/python3", "status": "ok", "complete": true, "scanDurationMs": 0]
        let package: [String: Any] = ["name": "base", "version": "1", "environmentId": "venv:test", "instanceId": "base-instance", "installPath": root + "/lib/python3.12/site-packages"]
        let provider: [String: Any] = ["id": "pip", "displayName": "pip", "status": "ok", "complete": true,
            "executablePath": root + "/bin/python3", "scanDurationMs": 0, "environments": [env], "packages": [package]]
        let snapshot: [String: Any] = ["schemaVersion": 2, "kind": "snapshot", "generatedAt": "2026-12-29T00:00:00Z",
            "tool": ["name": "sweep-pkg", "version": "0.4.0"], "host": host, "scope": ["pip"], "providers": [provider]]
        try write(JSONSerialization.data(withJSONObject: snapshot), "evidence/before.json", cli)
        var newPackage = package; newPackage["version"] = "2"
        var newProvider = provider; newProvider["packages"] = [newPackage]
        var after = snapshot; after["providers"] = [newProvider]
        var reportIndex = 0
        func report(_ value: [String: Any]) throws -> CLIResult {
            reportIndex += 1
            let path = "evidence/after-\(reportIndex).json"
            try write(JSONSerialization.data(withJSONObject: value), path, cli)
            return try cli.run(["task", "inspect", "evidence/base.json", "--before-snapshot", "evidence/before.json", "--after-snapshot", path, "--json"])
        }
        let valid = try report(after).jsonObject()
        XCTAssertTrue(rows(valid, "changes").contains { ($0["id"] as? String)?.hasPrefix("snapshot:") == true }, String(describing: valid))
        for kind in ["provider-failed", "provider-partial", "environment-failed", "unrelated", "environment-switch", "duplicate-provider", "duplicate-package", "missing-instance", "private-name", "private-version", "private-environment", "dotdot-root"] {
            var invalidProvider = newProvider
            var invalidEnvironment = env
            switch kind {
            case "provider-failed": invalidProvider["status"] = "failed"; invalidProvider["complete"] = false; invalidProvider["packages"] = []; invalidProvider["error"] = "failure"
            case "provider-partial": invalidProvider["complete"] = false
            case "environment-failed": invalidEnvironment["status"] = "failed"; invalidEnvironment["complete"] = false
            case "unrelated": invalidEnvironment["rootPath"] = cli.directory.appendingPathComponent("other/.venv").path
            case "environment-switch": invalidEnvironment["kind"] = "custom"
            case "duplicate-package": invalidProvider["packages"] = [newPackage, newPackage]
            case "private-name": var malformed = newPackage; malformed["name"] = "name\n--access-token=fixture-token-material"; invalidProvider["packages"] = [malformed]
            case "private-version": var malformed = newPackage; malformed["version"] = "2 --token=fixture-token-material"; invalidProvider["packages"] = [malformed]
            case "private-environment": invalidEnvironment["id"] = "venv:test\n--token=fixture-token-material"; var malformed = newPackage; malformed["environmentId"] = invalidEnvironment["id"]; invalidProvider["packages"] = [malformed]
            case "dotdot-root": invalidEnvironment["rootPath"] = root + "/../.venv"
            case "missing-instance": var missing = newPackage; missing.removeValue(forKey: "instanceId"); invalidProvider["packages"] = [missing]
            default: break
            }
            invalidProvider["environments"] = [invalidEnvironment]
            var invalid = after; invalid["providers"] = kind == "duplicate-provider" ? [invalidProvider, invalidProvider] : [invalidProvider]
            let result = try report(invalid)
            XCTAssertFalse((result.stdout + result.stderr).contains("fixture-token-material"), kind)
            if result.status == 0 {
                let doc = try result.jsonObject()
                XCTAssertTrue(rows(doc, "gaps").contains { ($0["code"] as? String)?.hasPrefix("task_snapshot") == true }, kind)
                XCTAssertFalse(rows(doc, "changes").contains { ($0["id"] as? String)?.hasPrefix("snapshot:") == true }, kind)
            } else { XCTAssertEqual(result.status, 1, kind) }
        }
    }

    private func environment(_ cli: CLIFixture, version: String) throws {
        try write(Data("version = 3.12.4".utf8), "project/.venv/pyvenv.cfg", cli)
        try write(Data("#!/bin/sh\nexit 99".utf8), "project/.venv/bin/python3", cli)
        try write(Data("Name: base\nVersion: \(version)\n".utf8), "project/.venv/lib/python3.12/site-packages/base.dist-info/METADATA", cli)
        try write(Data(), "project/.venv/lib/python3.12/site-packages/base.dist-info/RECORD", cli)
    }

    func testNewEnvironmentAndExistingPIDNewListenerRemainComparable() throws {
        let (cli, cat, _) = try fixture()
        let script = cli.directory.appendingPathComponent("controlled-service.py")
        let ready = cli.directory.appendingPathComponent("service-ready")
        let bound = cli.directory.appendingPathComponent("service-bound")
        let code = """
        import socket, sys, select
        with open(sys.argv[1], 'w') as f: f.write('ready')
        if not select.select([sys.stdin], [], [], 30)[0]: sys.exit(0)
        if not sys.stdin.readline(): sys.exit(0)
        s = socket.socket()
        s.bind(('127.0.0.1', 0))
        s.listen(1)
        with open(sys.argv[2], 'w') as f: f.write(str(s.getsockname()[1]))
        if select.select([sys.stdin], [], [], 30)[0]: sys.stdin.read()
        """
        try Data(code.utf8).write(to: script)
        let child = Process(), input = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", script.path, ready.path, bound.path, "argument-private-token"]
        child.environment = cat.environment
        child.currentDirectoryURL = cli.directory.appendingPathComponent("project")
        child.standardInput = input; child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        try child.run()
        addTeardownBlock { try input.fileHandleForWriting.close(); child.waitUntilExit() }
        func wait(_ path: URL) throws {
            let deadline = Date().addingTimeInterval(10)
            while !FileManager.default.fileExists(atPath: path.path), child.isRunning, Date() < deadline { usleep(10_000) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
        }
        try wait(ready)
        _ = try begin(cli, child, extra: ["--budget-bytes", "1"])
        try environment(cli, version: "1")
        try write(Data(repeating: 7, count: 16_384), "project/dist/output", cli)
        try input.fileHandleForWriting.write(contentsOf: Data("bind\n".utf8))
        try wait(bound)
        let doc = try cli.run(["task", "inspect", "evidence/base.json", "--json"]).jsonObject()
        XCTAssertEqual(doc["comparability"] as? String, "comparable")
        XCTAssertEqual((doc["budget"] as? [String: Any])?["status"] as? String, "exceeded")
        let changes = rows(doc, "changes")
        XCTAssertTrue(changes.contains { $0["category"] as? String == "artifact" })
        XCTAssertTrue(changes.contains { ($0["id"] as? String)?.hasPrefix("package:") == true })
        XCTAssertTrue(changes.contains { $0["category"] as? String == "service" })
        XCTAssertFalse(changes.contains { $0["category"] as? String == "process" })
        XCTAssertFalse(String(describing: doc).contains("argument-private-token"))
        let observation = try XCTUnwrap(doc["current"] as? [String: Any])
        XCTAssertEqual(rows(observation, "items").filter { $0["category"] as? String == "service" }.count, 1)
        let serviceChange = try XCTUnwrap(changes.first { $0["category"] as? String == "service" })
        let packageChange = try XCTUnwrap(changes.first { ($0["id"] as? String)?.hasPrefix("package:") == true })
        let dependencyFile = try XCTUnwrap(changes.first { ($0["id"] as? String)?.hasSuffix("/.venv/pyvenv.cfg") == true })
        let baseDigest = hash(try Data(contentsOf: cli.directory.appendingPathComponent("evidence/base.json")))
        var receiptArgs = [String]()
        for (index, entry) in [(serviceChange, "start_service"), (packageChange, "install"), (dependencyFile, "install")].enumerated() {
            let (change, operation) = entry
            let after = try XCTUnwrap(change["after"] as? [String: Any])
            let receipt: [String: Any] = ["schemaVersion": 2, "kind": "task_controller_receipt", "taskID": "one", "target": "host",
                "baselineSHA256": baseDigest, "operation": operation, "result": "succeeded", "observedAt": try XCTUnwrap(observation["observedAt"]),
                "changeID": try XCTUnwrap(change["id"]), "afterFingerprint": try XCTUnwrap(after["fingerprint"])]
            let data = try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
            let path = "evidence/service-receipt-\(index).json"
            try write(data, path, cli)
            receiptArgs += ["--receipt", path, "--receipt-sha256", hash(data)]
        }
        let finished = try cli.run(["task", "finish", "evidence/base.json", "--out", "evidence/service-report.json", "--summary", "--json"] + receiptArgs).jsonObject()
        XCTAssertEqual((finished["summary"] as? [String: Any])?["confirmedCount"] as? Int, 2)
        let next = try XCTUnwrap(finished["nextQuery"] as? [String])
        XCTAssertFalse(next.contains("--out"))
        let reproduced = try cli.run(Array(next.dropFirst())).jsonObject()
        XCTAssertEqual(reproduced["summary"] as? NSDictionary, finished["summary"] as? NSDictionary)
        XCTAssertEqual(rows(reproduced, "changes").first { $0["id"] as? String == dependencyFile["id"] as? String }?["attribution"] as? String, "observed_during_task")

    }

    func testEnvironmentReplacementOnlyBlocksItsPackagesAndSnapshotContinuity() throws {
        let (cli, child, _) = try fixture()
        try environment(cli, version: "1")
        _ = try begin(cli, child, extra: ["--budget-bytes", "1"])
        try FileManager.default.moveItem(at: cli.directory.appendingPathComponent("project/.venv"), to: cli.directory.appendingPathComponent("old-environment"))
        try environment(cli, version: "2")
        try write(Data(repeating: 3, count: 8192), "project/dist/new", cli)
        let doc = try cli.run(["task", "inspect", "evidence/base.json", "--json"]).jsonObject()
        XCTAssertEqual(doc["comparability"] as? String, "comparable")
        XCTAssertNotNil((doc["budget"] as? [String: Any])?["growthBytes"])
        XCTAssertTrue(rows(doc, "gaps").contains { $0["code"] as? String == "task_environment_incomparable" })
        XCTAssertTrue(rows(doc, "changes").contains { $0["category"] as? String == "artifact" })
        XCTAssertFalse(rows(doc, "changes").contains { ($0["id"] as? String)?.hasPrefix("package:") == true })
    }

    func testBudgetUsesDeduplicatedSignedOccupancyAndUnknownIsDistinct() throws {
        let (cli, child, _) = try fixture()
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("project/dist"), withIntermediateDirectories: false)
        _ = try begin(cli, child, extra: ["--budget-bytes", "8192"])
        try write(Data(repeating: 9, count: 8192), "project/dist/a", cli)
        try FileManager.default.linkItem(at: cli.directory.appendingPathComponent("project/dist/a"), to: cli.directory.appendingPathComponent("project/dist/b"))
        let reached = try cli.run(["task", "inspect", "evidence/base.json", "--json"]).jsonObject()
        XCTAssertEqual((reached["budget"] as? [String: Any])?["growthBytes"] as? Int, 8192)
        XCTAssertEqual((reached["budget"] as? [String: Any])?["status"] as? String, "reached")
        _ = try begin(cli, child, id: "negative", file: "negative.json", extra: ["--budget-bytes", "1"])
        for name in ["a", "b"] { try FileManager.default.moveItem(at: cli.directory.appendingPathComponent("project/dist/" + name), to: cli.directory.appendingPathComponent("saved-" + name)) }
        let negative = try cli.run(["task", "inspect", "evidence/negative.json", "--json"]).jsonObject()
        XCTAssertEqual((negative["budget"] as? [String: Any])?["growthBytes"] as? Int, -8192)
        XCTAssertEqual((negative["budget"] as? [String: Any])?["status"] as? String, "within")
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("project/link").path, withDestinationPath: "dist")
        let unknown = try begin(cli, child, id: "unknown", file: "unknown.json", extra: ["--budget-bytes", "1"])
        XCTAssertEqual((unknown["budget"] as? [String: Any])?["status"] as? String, "unknown")
        XCTAssertNil((unknown["budget"] as? [String: Any])?["growthBytes"])
        try write(Data(repeating: 4, count: 4096), "project/dist/known-addition", cli)
        try write(Data("{\"name\":\"new-package\",\"version\":\"1\"}".utf8), "project/node_modules/new-package/package.json", cli)
        let unknownReport = try cli.run(["task", "inspect", "evidence/unknown.json", "--json"]).jsonObject()
        XCTAssertEqual((unknownReport["budget"] as? [String: Any])?["status"] as? String, "unknown")
        XCTAssertTrue(rows(unknownReport, "changes").contains { ($0["id"] as? String)?.hasSuffix("/dist/known-addition") == true })
        XCTAssertTrue(rows(unknownReport, "changes").contains { ($0["id"] as? String)?.hasPrefix("package:") == true })
    }

    func testLargeBaselineCanBeReadAgainAndSummaryKeepsEvidenceComplete() throws {
        let (cli, child, _) = try fixture()
        let nested = (0..<3).map { String(repeating: "d", count: 160) + String($0) }.joined(separator: "/")
        for group in 0..<25 {
            let directory = cli.directory.appendingPathComponent("project/.build/\(group)/" + nested)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for file in 0..<200 {
                try Data().write(to: directory.appendingPathComponent(String(repeating: "module", count: 30) + "-\(file).o"))
            }
        }
        _ = try begin(cli, child, extra: ["--summary"])
        let path = cli.directory.appendingPathComponent("evidence/base.json")
        let before = try Data(contentsOf: path)
        XCTAssertGreaterThan(before.count, 8_388_608)
        XCTAssertTrue(child.isRunning)
        let inspect = try cli.run(["task", "inspect", "evidence/base.json", "--summary", "--json"]).jsonObject()
        XCTAssertEqual(inspect["comparability"] as? String, "comparable")
        XCTAssertEqual((inspect["summary"] as? [String: Any])?["changeCount"] as? Int, 0)
        XCTAssertEqual(try Data(contentsOf: path), before)
        XCTAssertTrue(child.isRunning)
    }

    func testProjectProcessFilterPreservesOnlyAssociationsUnlessPIDScopeIsExplicit() throws {
        let (cli, related, relatedInput) = try fixture(teardown: false)
        defer {
            do { try relatedInput.fileHandleForWriting.close(); related.waitUntilExit(); XCTAssertEqual(related.terminationStatus, 0, "Controlled related child did not observe EOF"); try FileManager.default.removeItem(at: cli.directory) }
            catch { XCTFail("Controlled fixture cleanup failed: \(error)") }
        }
        let neutral = Process(), input = Pipe()
        neutral.executableURL = related.executableURL
        neutral.arguments = related.arguments
        neutral.currentDirectoryURL = cli.directory
        neutral.environment = related.environment
        neutral.standardInput = input; neutral.standardOutput = FileHandle.nullDevice; neutral.standardError = FileHandle.nullDevice
        try neutral.run()
        defer {
            do { try input.fileHandleForWriting.close(); neutral.waitUntilExit(); XCTAssertEqual(neutral.terminationStatus, 0, "Controlled neutral child did not observe EOF") }
            catch { XCTFail("Controlled child cleanup failed: \(error)") }
        }
        let root = cli.directory.appendingPathComponent("project").resolvingSymlinksInPath().path
        let completed = expectation(description: "Explicit process observation")
        let outcome = TaskActivityOutcome()
        let pids = [related.processIdentifier, neutral.processIdentifier]
        Task.detached {
            do { outcome.store(.success(try await SystemResourceInspector().activity(root: root, pids: pids))) }
            catch { outcome.store(.failure(error)) }
            completed.fulfill()
        }
        wait(for: [completed], timeout: 10)
        let activity = try XCTUnwrap(outcome.load()).get()
        XCTAssertTrue(related.isRunning)
        XCTAssertTrue(neutral.isRunning)
        let scopedRoot = try XCTUnwrap(activity.scope.root)
        let associated = TaskInspector.projectActivityProcesses(activity, projectRoot: scopedRoot, explicitlyScoped: false)
        XCTAssertEqual(associated.map(\.pid), [related.processIdentifier])
        let explicit = TaskInspector.projectActivityProcesses(activity, projectRoot: scopedRoot, explicitlyScoped: true)
        XCTAssertEqual(Set(explicit.map(\.pid)), Set([related.processIdentifier, neutral.processIdentifier]))
    }

}

private final class TaskActivityOutcome: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<SystemResourceDocument, Error>?
    func store(_ result: Result<SystemResourceDocument, Error>) {
        lock.lock(); defer { lock.unlock() }; value = result
    }
    func load() -> Result<SystemResourceDocument, Error>? {
        lock.lock(); defer { lock.unlock() }; return value
    }
}
