import Foundation
import XCTest

final class ProjectOverviewCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let project = directory.appendingPathComponent("工作区/项目 ; $literal")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data(#"{"engines":{"node":"22"},"scripts":{"start":"touch sentinel"}}"#.utf8).write(to: project.appendingPathComponent("package.json"))
        try Data("private-test-token".utf8).write(to: project.appendingPathComponent(".env"))
        return cli
    }

    private func exitedPID() throws -> String {
        // Only request a PID created and reaped by this test, including validation regressions.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "exit 0"]
        try child.run()
        child.waitUntilExit()
        return String(child.processIdentifier)
    }

    private let path = "工作区/项目 ; $literal/src"
    private let root = "工作区"

    func testIncludesPreserveIndependentResultsAndStrictOutputsReport() throws {
        let cli = try fixture()
        // A selected Node command must not make this test depend on host-installed runtimes.
        try cli.script("node", "exit 99")
        let project = cli.directory.appendingPathComponent("工作区/项目 ; $literal")
        let bin = project.appendingPathComponent(".venv/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("[project]\nname='fixture'".utf8).write(to: project.appendingPathComponent("pyproject.toml"))
        try Data("3.11".utf8).write(to: project.appendingPathComponent(".python-version"))
        try Data("version = 3.12.4".utf8).write(to: project.appendingPathComponent(".venv/pyvenv.cfg"))
        let interpreter = bin.appendingPathComponent("python3")
        try Data("#!/bin/sh\ntouch sentinel\nexit 99\n".utf8).write(to: interpreter)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: interpreter.path)
        try verifyOverview(cli, expectedBlocker: "runtime_version_mismatch",
            environment: ["PATH": bin.path + ":" + cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    #if os(macOS)
    func testMissingNodePreservesP06EnvironmentBlocker() throws {
        // macOS's system tool directories do not supply Node; retain the original missing-runtime scenario.
        try verifyOverview(fixture(), expectedBlocker: "required_tool_missing")
    }
    #endif

    private func verifyOverview(_ cli: CLIFixture, expectedBlocker: String, environment: [String: String] = [:]) throws {
        let pid = try exitedPID()
        let args = ["project", "inspect", path, "--root", root, "--include", "environment", "--include", "activity", "--include", "space", "--pid", pid]
        let result = try cli.run(args + ["--json"], environment: environment)
        XCTAssertEqual(result.status, 0, result.stderr)
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "project_inspect")
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertEqual((doc["summary"] as? [String: Any])?["readiness"] as? String, "blocked")
        let sections = try XCTUnwrap(doc["sections"] as? [String: [String: Any]])
        XCTAssertEqual(Set(sections.keys), Set(["environment", "activity", "space"]))
        let doctor = try cli.run(["project", "doctor", path, "--root", root, "--json"], environment: environment).jsonObject()
        let tools = try XCTUnwrap(sections["environment"]?["tools"] as? [[String: Any]])
        let node = try XCTUnwrap(tools.first { $0["name"] as? String == "node" })
        if expectedBlocker == "required_tool_missing" {
            XCTAssertNil(node["selectedPath"])
        } else {
            XCTAssertEqual(node["selectedPath"] as? String, cli.directory.appendingPathComponent("node").resolvingSymlinksInPath().path)
            let python = try XCTUnwrap(tools.first { $0["name"] as? String == "python3" })
            XCTAssertEqual(python["version"] as? String, "3.12.4")
        }
        let size = try cli.run(["project", "size", path, "--root", root, "--json"], environment: environment).jsonObject()
        XCTAssertEqual((doc["summary"] as? [String: Any])?["blockerCount"] as? Int,
                       (doctor["summary"] as? [String: Any])?["blockerCount"] as? Int)
        XCTAssertEqual((doc["findings"] as? [[String: Any]])?.filter { $0["code"] as? String == expectedBlocker }.count, 1)
        let projectRoot = try XCTUnwrap(size["scanRoot"] as? String)
        let activity = try cli.run(["system", "activity", "--root", projectRoot, "--pid", pid, "--json"], environment: environment).jsonObject()
        for (name, separate) in [("environment", doctor), ("activity", activity), ("space", size)] {
            let section = try XCTUnwrap(sections[name])
            XCTAssertEqual(section["coverage"] as? String, separate["coverage"] as? String)
            XCTAssertEqual(section["summary"] as? NSDictionary, separate["summary"] as? NSDictionary)
            XCTAssertEqual(section["gaps"] as? NSArray, separate["gaps"] as? NSArray)
            XCTAssertEqual(section["scope"] as? NSDictionary, separate["scope"] as? NSDictionary)
            XCTAssertNotNil(section["generatedAt"])
        }
        XCTAssertTrue((doc["blockerCodes"] as? [String] ?? []).contains(expectedBlocker))
        let strict = try cli.run(args + ["--strict", "--json"], environment: environment)
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)) as? [String: Any])
        let short = try cli.run(args + ["--summary", "--json"], environment: environment).jsonObject()
        XCTAssertEqual(short["summary"] as? NSDictionary, doc["summary"] as? NSDictionary)
        let shortSections = try XCTUnwrap(short["sections"] as? [String: [String: Any]])
        for section in [short] + Array(shortSections.values) {
            for key in ["projects", "findings", "evidence", "tools", "processes", "bindings", "resources", "sharedFiles"] { XCTAssertNil(section[key], key) }
            for key in ["scope", "coverage", "gaps", "summary", "blockerCodes", "nextQuery"] { XCTAssertNotNil(section[key], key) }
        }
        let query = try XCTUnwrap(short["nextQuery"] as? [String])
        XCTAssertEqual(query.filter { $0 == "--include" }.count, 3)
        XCTAssertTrue(query.contains(pid))
        var ids = [String]()
        var refs = [String]()
        func visit(_ value: Any) {
            if let object = value as? [String: Any] {
                if let evidence = object["evidence"] as? [[String: Any]] { ids += evidence.compactMap { $0["id"] as? String } }
                refs += object["evidenceRefs"] as? [String] ?? []
                object.values.forEach(visit)
            } else if let array = value as? [Any] { array.forEach(visit) }
        }
        visit(doc)
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertTrue(Set(refs).isSubset(of: Set(ids)))
        let topIDs = Set((doc["evidence"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
        XCTAssertTrue(Set(refs).isSubset(of: topIDs))
        for section in sections.values { XCTAssertNil(section["evidence"]) }
        let text = try cli.run(args + ["--summary"], environment: environment)
        XCTAssertEqual(text.status, 0)
        for word in ["blocked", "partial", "environment", "activity", "space", expectedBlocker, pid, "Next query"] { XCTAssertTrue(text.stdout.contains(word), word) }
        for output in [result.stdout, strict.stdout, text.stdout, text.stderr] { XCTAssertFalse(output.contains("private-test-token")); XCTAssertFalse(output.contains("\u{001B}[")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("sentinel").path))
    }

    func testSpaceAndActivityTextRetainAccountingStatisticsAndUnavailableState() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("工作区/项目 ; $literal")
        let artifact = project.appendingPathComponent("output")
        try Data(repeating: 42, count: 1_048_576).write(to: artifact)
        try FileManager.default.linkItem(at: artifact, to: project.appendingPathComponent("output-link"))
        let pid = try exitedPID()
        let args = ["project", "inspect", path, "--root", root, "--include", "activity", "--include", "space", "--pid", pid]
        let doc = try cli.run(args + ["--json"]).jsonObject()
        let sections = try XCTUnwrap(doc["sections"] as? [String: [String: Any]])
        let space = try XCTUnwrap(sections["space"])
        let accounting = try XCTUnwrap(space["spaceAccounting"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(accounting["pathBytes"] as? Int64), try XCTUnwrap(accounting["footprintBytes"] as? Int64))
        for flags in [[], ["--summary"]] {
            let text = try cli.run(args + flags)
            XCTAssertEqual(text.status, 0)
            try assertSpaceStatistics(text.stdout, section: space)
            try assertActivityStatistics(text.stdout, section: XCTUnwrap(sections["activity"]))
        }
        let denied = project.appendingPathComponent("denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let partial = try cli.run(args + ["--json"]).jsonObject()
        let partialSpace = try XCTUnwrap((partial["sections"] as? [String: [String: Any]])?["space"])
        XCTAssertEqual((partialSpace["spaceAccounting"] as? [String: Any])?["measurementComplete"] as? Bool, false)
        for flags in [[], ["--summary"]] {
            try assertSpaceStatistics(cli.run(args + flags).stdout, section: partialSpace)
            let missing = try cli.run(["project", "inspect", "missing", "--include", "activity", "--include", "space", "--pid", pid] + flags)
            XCTAssertEqual(missing.status, 1)
            XCTAssertTrue(missing.stdout.contains("Activity observations unavailable"))
            XCTAssertTrue(missing.stdout.contains("Space measurement unavailable"))
            XCTAssertFalse(missing.stdout.contains("Footprint 0 bytes"))
            XCTAssertFalse(missing.stdout.contains("Processes 0, bindings 0"))
        }
    }

    private func assertSpaceStatistics(_ text: String, section: [String: Any]) throws {
        let accounting = try XCTUnwrap(section["spaceAccounting"] as? [String: Any])
        let stats = try XCTUnwrap(section["summary"] as? [String: Any])
        let footprint = try XCTUnwrap(accounting["footprintBytes"] as? Int64)
        let pathBytes = try XCTUnwrap(accounting["pathBytes"] as? Int64)
        let complete = try XCTUnwrap(accounting["measurementComplete"] as? Bool)
        XCTAssertTrue(text.contains("Footprint \(footprint) bytes · by path \(pathBytes) bytes · measurement \(complete ? "stable" : "incomplete")"))
        XCTAssertTrue(text.contains("Projects \(try XCTUnwrap(stats["projectCount"] as? Int)), files \(try XCTUnwrap(stats["fileCount"] as? Int)), entries \(try XCTUnwrap(stats["directoryEntryCount"] as? Int))"))
        if let own = accounting["privateBytes"] as? Int64 {
            XCTAssertTrue(text.contains("Private \(own), retained \(try XCTUnwrap(accounting["retainedSharedBytes"] as? Int64)), conditional shared \(try XCTUnwrap(accounting["reclaimableSharedBytes"] as? Int64)), unresolved \(try XCTUnwrap(accounting["unresolvedBytes"] as? Int64)) bytes"))
        }
        for reason in try XCTUnwrap(accounting["confidenceReasons"] as? [String]) { XCTAssertTrue(text.contains("Unresolved " + reason)) }
        XCTAssertNil(accounting["estimatedImmediateReclaimBytes"])
        XCTAssertFalse(text.contains("Estimated immediate reclaim"))
        XCTAssertTrue(text.contains("Blockers none"))
        XCTAssertFalse(text.components(separatedBy: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "Blockers" })
        XCTAssertTrue(text.contains("Issues \(try XCTUnwrap(stats["issueCount"] as? Int)), blockers \(try XCTUnwrap(stats["blockerCount"] as? Int)), gaps \(try XCTUnwrap(stats["gapCount"] as? Int))"))
    }

    private func assertActivityStatistics(_ text: String, section: [String: Any]) throws {
        let stats = try XCTUnwrap(section["summary"] as? [String: Any])
        XCTAssertTrue(text.contains("Processes \(try XCTUnwrap(stats["processCount"] as? Int)), bindings \(try XCTUnwrap(stats["bindingCount"] as? Int)), exclusive \(try XCTUnwrap(stats["exclusiveCount"] as? Int)), shared \(try XCTUnwrap(stats["sharedCount"] as? Int)), unattributed \(try XCTUnwrap(stats["unattributedCount"] as? Int))"))
        XCTAssertTrue(text.contains("Issues \(try XCTUnwrap(stats["issueCount"] as? Int)), blockers \(try XCTUnwrap(stats["blockerCount"] as? Int)), gaps \(try XCTUnwrap(stats["gapCount"] as? Int))"))
    }

    func testLiveActivityKeepsVisibleScopeBindingIdentityAndRedaction() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("工作区/项目 ; $literal")
        let ready = cli.directory.appendingPathComponent("ready")
        let script = cli.directory.appendingPathComponent("service.py")
        try Data("""
        import os, socket, select, sys
        s = socket.socket()
        s.bind(('127.0.0.1', 0))
        s.listen(1)
        with open(sys.argv[1] + '.tmp', 'w') as f: f.write(str(s.getsockname()[1]))
        os.replace(sys.argv[1] + '.tmp', sys.argv[1])
        select.select([sys.stdin], [], [], 30)
        """.utf8).write(to: script)
        let input = Pipe()
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", script.path, ready.path, "--token=process-test-token"]
        child.currentDirectoryURL = project
        child.environment = ["HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
                             "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
                             "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path,
                             "PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                             "TEST_SECRET": "environment-test-token"]
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            child.waitUntilExit()
        }
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready.path), child.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        let port = try XCTUnwrap(Int(String(contentsOf: ready, encoding: .utf8)))
        let pid = String(child.processIdentifier)
        let args = ["project", "inspect", path, "--root", root, "--include", "activity", "--include", "activity", "--pid", pid, "--pid", pid]
        let result = try cli.run(args + ["--json"])
        let doc = try result.jsonObject()
        let sections = try XCTUnwrap(doc["sections"] as? [String: [String: Any]])
        XCTAssertEqual(Set(sections.keys), Set(["activity"]))
        XCTAssertEqual((doc["summary"] as? [String: Any])?["readiness"] as? String, "unknown")
        let activity = try XCTUnwrap(sections["activity"])
        let scope = try XCTUnwrap(activity["scope"] as? [String: Any])
        XCTAssertEqual(scope["visibility"] as? String, "explicit_pids")
        XCTAssertEqual(scope["pids"] as? [Int], [Int(child.processIdentifier)])
        XCTAssertTrue((scope["root"] as? String)?.hasSuffix("/项目 ; $literal") == true)
        let processes = try XCTUnwrap(activity["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.count, 1)
        XCTAssertEqual(processes.first?["pid"] as? Int, Int(child.processIdentifier))
        XCTAssertNotNil(processes.first?["startedAt"])
        let text = try cli.run(args)
        XCTAssertEqual(text.status, 0)
        try assertActivityStatistics(text.stdout, section: activity)
        let startedAt = try XCTUnwrap(processes.first?["startedAt"] as? String)
        XCTAssertTrue(text.stdout.contains("PID \(pid) started \(startedAt)"))
        XCTAssertTrue(text.stdout.contains("Stop risk: \(try XCTUnwrap(processes.first?["stopRisk"] as? String)) Automatic stop is not authorized."))
        try assertActivityStatistics(cli.run(args + ["--summary"]).stdout, section: activity)
        XCTAssertFalse(processes.first?["automaticStopAllowed"] as? Bool ?? true)
        let bindings = try XCTUnwrap(activity["bindings"] as? [[String: Any]])
        XCTAssertTrue(bindings.contains { $0["port"] as? Int == port && $0["address"] as? String == "127.0.0.1" })
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        let ids = Set(evidence.compactMap { $0["id"] as? String })
        for item in processes + bindings {
            XCTAssertTrue(Set(item["evidenceRefs"] as? [String] ?? []).isSubset(of: ids))
        }
        XCTAssertTrue(evidence.filter { ($0["id"] as? String)?.hasPrefix("activity:") == true }.allSatisfy { $0["observedAt"] != nil })
        let query = try XCTUnwrap(doc["nextQuery"] as? [String])
        XCTAssertEqual(query.filter { $0 == "--pid" }.count, 1)
        XCTAssertEqual(query.filter { $0 == "--include" }.count, 1)
        for secret in ["process-test-token", "environment-test-token", "private-test-token"] { XCTAssertFalse((result.stdout + result.stderr).contains(secret)) }
    }

    func testOptionalSpaceHonorsLinksAndDefaultDoesNotTraverseDependencies() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("工作区/项目 ; $literal")
        let denied = project.appendingPathComponent("node_modules/denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let outside = cli.directory.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("outside-test-token".utf8).write(to: outside.appendingPathComponent("secret"))
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("escape"), withDestinationURL: outside)
        let base = ["project", "inspect", path, "--root", root]
        let plain = try cli.run(base + ["--json"]).jsonObject()
        XCTAssertEqual(plain["coverage"] as? String, "complete")
        XCTAssertNil(plain["sections"])
        let measured = try cli.run(base + ["--include", "space", "--json"])
        let doc = try measured.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertFalse((measured.stdout + measured.stderr).contains("outside-test-token"))
        XCTAssertEqual(try cli.run(["project", "inspect", project.appendingPathComponent("escape").path, "--root", project.path, "--include", "space"]).status, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("sentinel").path))
    }

    func testDefaultStaysLightweightAndIncludesAreCanonicalAndValidated() throws {
        let cli = try fixture()
        let plain = try cli.run(["project", "inspect", path, "--root", root, "--json"]).jsonObject()
        XCTAssertNil(plain["sections"])
        XCTAssertEqual((plain["summary"] as? [String: Any])?["readiness"] as? String, "unknown")
        let base = ["project", "inspect", path, "--root", root]
        let one = try cli.run(base + ["--include", "space", "--include", "environment", "--include", "space", "--json"]).jsonObject()
        let two = try cli.run(base + ["--include", "environment", "--include", "space", "--json"]).jsonObject()
        XCTAssertEqual(one["summary"] as? NSDictionary, two["summary"] as? NSDictionary)
        XCTAssertEqual(one["nextQuery"] as? [String], two["nextQuery"] as? [String])
        let pid = try exitedPID()
        for flags in [["--include", "other"], ["--pid", pid], ["--include", "space", "--pid", pid], ["--include", "activity", "--pid", "0"], ["--include", "activity", "--pid", "-2"]] {
            XCTAssertEqual(try cli.run(base + flags).status, 2)
        }
        let help = try cli.run(["project", "inspect", "--help"])
        for word in ["--include", "environment", "activity", "space", "--pid"] { XCTAssertTrue(help.stdout.contains(word), word) }
        for shell in ["bash", "zsh", "fish"] {
            let completion = try cli.run(["completion", shell])
            XCTAssertEqual(completion.status, 0)
            XCTAssertTrue(completion.stdout.contains("--include"))
        }
        let missing = try cli.run(["project", "inspect", "missing", "--include", "space", "--json"])
        XCTAssertEqual(missing.status, 1)
        let unavailable = try cli.run(["project", "inspect", "missing", "--include", "activity", "--pid", pid, "--json"])
        XCTAssertEqual(unavailable.status, 1)
        let unavailableDoc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(unavailable.stdout.utf8)) as? [String: Any])
        let unavailableActivity = try XCTUnwrap((unavailableDoc["sections"] as? [String: [String: Any]])?["activity"])
        XCTAssertEqual(unavailableActivity["coverage"] as? String, "unavailable")
        XCTAssertNil(unavailableActivity["memory"])
        XCTAssertEqual((unavailableActivity["processes"] as? [Any])?.count, 0)
        XCTAssertEqual(try cli.run(["project", "inspect", "../outside", "--root", root, "--include", "space"]).status, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }
}
