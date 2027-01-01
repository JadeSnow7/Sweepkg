import Foundation
import XCTest
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class AgentCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let root = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("scope"), withIntermediateDirectories: false)
        return cli
    }

    private func json(_ text: String) throws -> [String: Any] {
        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertFalse(text.contains("\u{001B}"))
        let value = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(value["schemaVersion"] as? Int, 2)
        return value
    }

    private func diagnostic(_ result: CLIResult, code: String, status: Int32) throws {
        XCTAssertEqual(result.status, status, result.stderr)
        let issue = try json(result.stderr)
        XCTAssertEqual(issue["kind"] as? String, "agent_diagnostic")
        XCTAssertEqual(issue["code"] as? String, code, result.stderr)
        XCTAssertEqual(issue["exitCode"] as? Int32, result.status)
        XCTAssertEqual(result.stderr.split(separator: "\n").count, 1)
    }

    private func report(_ result: CLIResult, phase: String, kind: String) throws -> [String: Any] {
        let envelope = try json(result.stdout)
        XCTAssertEqual(envelope["kind"] as? String, "resource_report")
        XCTAssertEqual(envelope["executionAllowed"] as? Bool, false)
        XCTAssertEqual(envelope["phase"] as? String, phase)
        let document = try XCTUnwrap(envelope["document"] as? [String: Any])
        XCTAssertEqual(document["kind"] as? String, kind)
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        if let coverage = document["coverage"] as? String { XCTAssertEqual(envelope["coverage"] as? String, coverage) }
        return document
    }

    func testDiscoveryHelpAndNoWriteOrImplicitHostCommands() throws {
        let cli = try fixture()
        let features = try cli.run(["agent", "capabilities", "--json"]).jsonObject()
        XCTAssertEqual(features["kind"] as? String, "agent_capabilities")
        XCTAssertEqual(features["interactive"] as? Bool, false)
        XCTAssertEqual(features["executionAllowed"] as? Bool, false)
        let local = try XCTUnwrap(features["localMetadata"] as? [String: Any])
        XCTAssertEqual(local["commands"] as? [String], ["disk", "estimate", "graph", "plan"])
        XCTAssertEqual(local["graphProviders"] as? [String], ["homebrew_formula", "homebrew_cask", "npm"])
        XCTAssertEqual(local["flag"] as? String, "--local-metadata")
        XCTAssertEqual(local["launchesPackageManagers"] as? Bool, false)
        XCTAssertEqual(local["inspectsRunningProcesses"] as? Bool, false)
        let documents = try XCTUnwrap(features["documents"] as? [String: String])
        XCTAssertEqual(Set(documents.keys), ["scan", "disk", "graph", "estimate", "plan", "verify"])
        let help = try cli.run(["agent", "--help"])
        XCTAssertEqual(help.status, 0)
        XCTAssertTrue(help.stdout.contains("130") && help.stdout.contains("--strict"))
        XCTAssertTrue(help.stderr.isEmpty)
        for args in [[], ["scan"], ["disk"], ["graph"], ["estimate"], ["plan"], ["verify", "baseline"],
                     ["graph", "--provider", "unknown"], ["scan", "--root", ""],
                     ["graph", "--provider", "cargo", "--env-path", "scope", "--only-env-path"],
                     ["graph", "--provider", "npm", "--provider", "gem", "--env-path", "scope", "--only-env-path"],
                     ["graph", "--provider", "npm", "--env-path", ""],
                     ["graph", "--provider", "npm", "--env-path", "scope", "--current-env-only"],
                     ["disk", "--root", "scope", "--max-depth", "-1"], ["disk", "--root", "scope", "--min-percent", "nan"],
                     ["plan", "--root", "scope", "--volume", "scope", "--goal-bytes", "0"],
                     ["plan", "--root", "scope", "--volume", "scope", "--goal-bytes", "1", "--apply"],
                     ["ops", "uninstall", "fixture", "--apply"], ["apply", "artifact.json"]] {
            let result = try cli.run(["agent"] + args)
            XCTAssertTrue(result.stdout.isEmpty, result.stdout)
            try diagnostic(result, code: "invalid_arguments", status: 2)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("state").path))
    }

    func testStrictKeepsPartialDataAndReportsUnreadableOrMissingScopes() throws {
        let cli = try fixture()
        let root = cli.directory.appendingPathComponent("scope")
        let args = ["agent", "scan", "--root", "scope"]
        let complete = try cli.run(args)
        XCTAssertEqual(try complete.jsonObject()["coverage"] as? String, "complete")
        try Data("source".utf8).write(to: root.appendingPathComponent("example.swift"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("alias").path, withDestinationPath: "../outside")
        let denied = root.appendingPathComponent("denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        for strict in [false, true] {
            let result = try cli.run(args + (strict ? ["--strict", "--json"] : []))
            try diagnostic(result, code: "partial", status: strict ? 1 : 0)
            let document = try report(result, phase: "scan", kind: "project_size")
            let gaps = try XCTUnwrap(document["gaps"] as? [[String: Any]])
            XCTAssertTrue(gaps.contains { $0["code"] as? String == "directory_link_skipped" })
            XCTAssertTrue(gaps.contains { $0["code"] as? String == "directory_access_denied" })
            let resources = try XCTUnwrap(document["resources"] as? [[String: Any]])
            XCTAssertTrue(resources.contains { $0["category"] as? String == "source" })
        }
        let missing = try cli.run(["agent", "scan", "--root", "absent"])
        try diagnostic(missing, code: "unavailable", status: 1)
        _ = try report(missing, phase: "scan", kind: "project_size")
        let failure = try cli.run(["agent", "disk", "--root", "absent"])
        try diagnostic(failure, code: "report_failed", status: 1)
        XCTAssertTrue(failure.stdout.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testGraphUsesOnlyRequestedProvidersAndRetainsPartialNodes() throws {
        let cli = try fixture()
        try cli.installNpmPackages(["base": [:], "web": ["base": "5"]])
        let flags = ["--provider", "npm", "--current-env-only", "--no-size"]
        let agent = try cli.run(["agent", "graph"] + flags)
        XCTAssertEqual(agent.status, 0, agent.stderr)
        let doc = try report(agent, phase: "scan", kind: "graph")
        let legacy = try cli.run(["graph", "--json", "--no-registry"] + flags).jsonObject()
        for key in ["nodes", "edges", "clusters", "clusterLinks"] {
            XCTAssertEqual(doc[key] as? NSArray, legacy[key] as? NSArray)
        }
        let result = try cli.run(["agent", "graph", "--provider", "pip", "--strict"] + flags)
        try diagnostic(result, code: "partial", status: 1)
        let partial = try report(result, phase: "scan", kind: "graph")
        XCTAssertEqual(partial["nodes"] as? NSArray, doc["nodes"] as? NSArray)
        let gaps = try XCTUnwrap(try json(result.stdout)["gaps"] as? [[String: Any]])
        XCTAssertTrue(gaps.contains { $0["code"] as? String == "provider_failed" && $0["subject"] as? String == "pip" })
        let failure = try cli.run(["agent", "graph", "--provider", "pip", "--current-env-only", "--no-size"])
        try diagnostic(failure, code: "unavailable", status: 1)
    }

    func testInterruptStopsOnlyTheOwnedReadProbeAndReturnsOneDiagnostic() throws {
        let cli = try fixture()
        let marker = cli.directory.appendingPathComponent("probe-ready")
        try cli.script("npm", """
            echo "$$" > '\(marker.path)'
            exec /bin/sleep 8
            """)
        var sentAt: Date?
        let result = try cli.run(["agent", "graph", "--provider", "npm", "--current-env-only", "--no-size"]) { process in
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning && !FileManager.default.fileExists(atPath: marker.path) && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            guard process.isRunning && FileManager.default.fileExists(atPath: marker.path) else {
                XCTFail("The synthetic provider did not start")
                return
            }
            sentAt = Date()
            process.interrupt()
        }
        XCTAssertLessThan(Date().timeIntervalSince(try XCTUnwrap(sentAt)), 4)
        XCTAssertTrue(result.stdout.isEmpty)
        try diagnostic(result, code: "cancelled", status: 130)
        let pid = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = kill(try XCTUnwrap(Int32(pid)), 0)
        let error = errno
        XCTAssertEqual(probe, -1)
        XCTAssertEqual(error, ESRCH)
    }

    func testEstimateDoesNotMutateAndOfflineVerificationSeparatesVolumeDeltas() throws {
        let cli = try fixture()
        let path = "scope/fixture"
        let file = cli.directory.appendingPathComponent(path)
        let data = Data(repeating: 31, count: 65_536)
        try data.write(to: file)
        let estimate = try cli.run(["agent", "estimate", "--path", path])
        XCTAssertEqual(estimate.status, 0, estimate.stderr)
        let first = try report(estimate, phase: "estimate", kind: "reclaim_estimate")
        XCTAssertNil(first["footprintReducedBytes"])
        XCTAssertEqual(try Data(contentsOf: file), data)
        let before = ["reclaim", "checkpoint", "before.json", "--path", path, "--json"]
        XCTAssertEqual(try cli.run(before).status, 0)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try cli.run(["reclaim", "checkpoint", "after.json", "--path", path, "--json"]).status, 0)
        try data.write(to: file) // Offline verification must ignore this new live version.
        let result = try cli.run(["agent", "verify", "before.json", "after.json"])
        XCTAssertEqual(result.status, 0, result.stderr)
        let compared = try report(result, phase: "verification", kind: "reclaim_verification")
        XCTAssertEqual(compared["footprintReducedBytes"] as? Int, first["totalFootprintBytes"] as? Int)
        XCTAssertNotNil(compared["volumeDeltas"])
        XCTAssertEqual(try Data(contentsOf: file), data)
        let invalid = try cli.run(["agent", "verify", "before.json", path])
        try diagnostic(invalid, code: "report_failed", status: 1)
        XCTAssertTrue(invalid.stdout.isEmpty)
    }
}
