import Foundation
import XCTest
import SweepPkgCore
import SweepPkgPresentation

final class ReclaimPlanCommandTests: XCTestCase {
    private func service(_ cli: CLIFixture, entry: String = "child.py", cwd: String = ".", arguments: [String] = []) throws -> (Process, Pipe) {
        let script = cli.directory.appendingPathComponent(entry)
        let ready = cli.directory.appendingPathComponent("child-ready")
        try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("import sys,select,os\nopen(sys.argv[1], 'w').close()\nselect.select([sys.stdin], [], [], 45)\n".utf8).write(to: script)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", cwd == "." ? entry : "../" + entry, ready.path] + arguments
        child.currentDirectoryURL = cli.directory.appendingPathComponent(cwd)
        child.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path, "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path, "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path]
        let input = Pipe()
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let deadline = Date().addingTimeInterval(5)
        while child.isRunning && !FileManager.default.fileExists(atPath: ready.path) && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        guard FileManager.default.fileExists(atPath: ready.path) else {
            try input.fileHandleForWriting.close()
            if child.isRunning { child.waitUntilExit() }
            throw NSError(domain: "ReclaimPlanFixture", code: 1)
        }
        return (child, input)
    }

    func testProjectionMatchesBothCLIPathsUnderProtectionAndIncompleteEvidence() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let root = cli.directory.appendingPathComponent("workspace")
        let cache = root.appendingPathComponent(".pytest_cache")
        let entry = cache.appendingPathComponent("entry")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("[project]\nname='fixture'".utf8).write(to: root.appendingPathComponent("pyproject.toml"))
        try Data(repeating: 42, count: 32_768).write(to: entry)
        let (child, input) = try service(cli)
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.waitUntilExit() } }
        let pid = child.processIdentifier
        let inventory = InventoryProjection(try ProjectSpaceInspector().inventory(root: root.path))
        let cacheID = try XCTUnwrap(inventory.rows.first { $0.category == "cache" }?.resourceID)
        for protection in [[], [entry.path], [root.appendingPathComponent("missing").path]] {
            let report = try ReclaimPlanner().preview(roots: [root.path], volume: root.path, goalBytes: 1,
                                                     protect: protection, pids: [pid])
            let view = PlanProjection(report)
            let args = ["--root", root.path, "--volume", root.path, "--goal-bytes", "1", "--pid", String(pid)]
                + protection.flatMap { ["--protect", $0] }
            let agent = try cli.run(["agent", "plan", "--strict"] + args)
            XCTAssertEqual(agent.status, report.coverage == .complete ? 0 : 1, agent.stderr)
            let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(agent.stdout.utf8)) as? [String: Any])
            XCTAssertEqual(envelope["coverage"] as? String, view.report.coverage.rawValue)
            XCTAssertEqual(envelope["executionAllowed"] as? Bool, false)
            let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(view.choices.map(\.plan))) as? NSArray)
            let doc = try XCTUnwrap(envelope["document"] as? [String: Any])
            XCTAssertEqual(doc["plans"] as? NSArray, expected)
            XCTAssertEqual(doc["observationID"] as? String, view.report.document.observationID)
            let legacy = try cli.run(["reclaim", "plan", "--json"] + args).jsonObject()
            XCTAssertEqual(legacy["plans"] as? NSArray, expected)
            XCTAssertEqual(legacy["observationID"] as? String, view.report.document.observationID)
            XCTAssertFalse(view.choices.isEmpty)
            for choice in view.choices {
                XCTAssertEqual(choice.estimatedBytes, choice.plan.spaceAccounting.estimatedImmediateReclaimBytes)
                switch choice.decision(for: cacheID) {
                case .proposed(let item):
                    XCTAssertTrue(protection.isEmpty)
                    XCTAssertTrue(item.reasonCodes.isEmpty)
                case .excluded(let item):
                    XCTAssertFalse(protection.isEmpty)
                    XCTAssertFalse(item.reasonCodes.isEmpty)
                case nil: XCTFail("A measured cache disappeared from this choice")
                }
                XCTAssertNil(choice.decision(for: "unknown"))
            }
        }
        XCTAssertTrue(child.isRunning)
        XCTAssertEqual(try Data(contentsOf: entry).count, 32_768)
    }

    func testPlanExplicitScopeSummaryProtectionAndStrictOutput() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let root = cli.directory.appendingPathComponent("workspace")
        let cache = root.appendingPathComponent(".pytest_cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("[project]\nname='fixture'".utf8).write(to: root.appendingPathComponent("pyproject.toml"))
        let data = Data(repeating: 9, count: 8192)
        try data.write(to: cache.appendingPathComponent("entry"))
        let (child, input) = try service(cli)
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.waitUntilExit() } }
        let args = ["reclaim", "plan", "--root", root.path, "--volume", root.path,
                    "--goal-bytes", "8192", "--pid", String(child.processIdentifier)]
        let result = try cli.run(args + ["--json"])
        XCTAssertEqual(result.status, 0, result.stderr)
        guard result.status == 0 else { return }
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "reclaim_plan")
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        XCTAssertEqual(doc["executionAllowed"] as? Bool, false)
        let scope = try XCTUnwrap(doc["scope"] as? [String: Any])
        XCTAssertEqual(scope["pids"] as? [Int32], [child.processIdentifier])
        let plans = try XCTUnwrap(doc["plans"] as? [[String: Any]])
        XCTAssertFalse(plans.isEmpty)
        let selected = plans.flatMap { $0["selected"] as? [[String: Any]] ?? [] }
        XCTAssertTrue(selected.contains { $0["path"] as? String == (scope["roots"] as? [String])?.first.map { $0 + "/.pytest_cache" } }, result.stdout)
        let protected = try cli.run(args + ["--protect", cache.appendingPathComponent("entry").path, "--json"]).jsonObject()
        for plan in protected["plans"] as? [[String: Any]] ?? [] {
            XCTAssertTrue((plan["selected"] as? [[String: Any]] ?? []).isEmpty)
            XCTAssertTrue((plan["excluded"] as? [[String: Any]] ?? []).contains { ($0["reasonCodes"] as? [String])?.contains("user_protected") == true })
        }
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        for key in ["scope", "coverage", "gaps", "summary", "blockerCodes", "nextQuery"] { XCTAssertNotNil(summary[key]) }
        XCTAssertNil(summary["findings"])
        XCTAssertNil(summary["volumeDiagnostics"])
        for plan in summary["plans"] as? [[String: Any]] ?? [] { XCTAssertNil(plan["selected"]); XCTAssertNil(plan["excluded"]) }
        let strict = try cli.run(args + ["--protect", root.appendingPathComponent("missing").path, "--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)))
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("Read-only reclaim plan"))
        XCTAssertTrue(text.stdout.contains("Next query"))
        XCTAssertEqual(try Data(contentsOf: cache.appendingPathComponent("entry")), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testPlanRejectsInvalidInputsAndReportsMissingRoot() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let base = ["reclaim", "plan", "--root", cli.directory.path, "--volume", cli.directory.path]
        for goal in ["0", "-1", "wat", "9223372036854775808"] {
            XCTAssertEqual(try cli.run(base + ["--goal-bytes", goal]).status, 2)
        }
        XCTAssertEqual(try cli.run(["reclaim", "plan", "--volume", cli.directory.path, "--goal-bytes", "1"]).status, 2)
        XCTAssertEqual(try cli.run(base + ["--goal-bytes", "1", "--preserve-recent-days", "-1"]).status, 2)
        let missing = try cli.run(["reclaim", "plan", "--root", cli.directory.appendingPathComponent("missing").path,
                                   "--volume", cli.directory.path, "--goal-bytes", "1", "--json"])
        XCTAssertEqual(missing.status, 1)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(missing.stdout.utf8)))
        let help = try cli.run(["reclaim", "plan", "--help"])
        XCTAssertTrue(help.stdout.contains("--protect"))
        XCTAssertTrue(help.stdout.contains("--pid"))
    }
    func testRelativeNpxEntryRemainsInUseAfterScriptCloses() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("neutral"), withIntermediateDirectories: false)
        let unused = cli.directory.appendingPathComponent("workspace/.npm/_npx/unused")
        try FileManager.default.createDirectory(at: unused, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: unused.appendingPathComponent("data"))
        let (child, input) = try service(cli, entry: "workspace/.npm/_npx/active/entry.py", cwd: "neutral", arguments: ["--password", unused.path, "token-secret"])
        defer { try? input.fileHandleForWriting.close(); if child.isRunning { child.waitUntilExit() } }
        let result = try cli.run(["reclaim", "plan", "--root", "workspace", "--volume", "workspace", "--goal-bytes", "1", "--pid", String(child.processIdentifier), "--json"])
        let doc = try result.jsonObject()
        let plans = try XCTUnwrap(doc["plans"] as? [[String: Any]])
        let exclusions = plans.flatMap { $0["excluded"] as? [[String: Any]] ?? [] }
        XCTAssertTrue(exclusions.contains { ($0["path"] as? String)?.hasSuffix("/_npx/active") == true && ($0["reasonCodes"] as? [String])?.contains("active_resource") == true }, result.stdout)
        XCTAssertTrue(plans.flatMap { $0["selected"] as? [[String: Any]] ?? [] }.contains { ($0["path"] as? String)?.hasSuffix("/_npx/unused") == true })
        XCTAssertFalse(result.stdout.contains("token-secret"))
        XCTAssertFalse(result.stdout.contains("--password"))
    }

}
