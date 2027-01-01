import Foundation
import XCTest
import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class SystemCommandTests: XCTestCase, @unchecked Sendable {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }

    // The child closes its script before readiness and exits on stdin EOF or its own deadline.
    private func service(_ cli: CLIFixture, udp: Bool = false, sharedCache: Bool = false, burnCPU: Bool = false, name: String = "", lifetime: Double = 45) throws -> (Process, Pipe, Int) {
        for name in ["workspace/a", "workspace/b", "workspace/a/_npx/cache", "workspace/_npx/cache", "workspace/neutral"] {
            let dir = cli.directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        for name in ["a", "b"] { try Data("{}".utf8).write(to: cli.directory.appendingPathComponent("workspace/\(name)/package.json")) }
        let script = cli.directory.appendingPathComponent(sharedCache ? "workspace/_npx/cache/entry.py" : "workspace/a/_npx/cache/entry.py")
        let ready = cli.directory.appendingPathComponent("ready" + name)
        let source = """
        import socket, sys, select, os, time
        f = open('../b/shared', 'w+')
        s = socket.socket(socket.AF_INET, socket.\(udp ? "SOCK_DGRAM" : "SOCK_STREAM"))
        s.bind(('127.0.0.1', 0))
        \(udp ? "" : "s.listen(1)")
        with open(sys.argv[1] + '.tmp', 'w') as ready: ready.write(str(s.getsockname()[1]))
        if \(burnCPU ? "True" : "False"):
            deadline = time.monotonic() + 0.3
            while time.monotonic() < deadline: pass
        with open(sys.argv[1] + '-cpu', 'w') as metric: metric.write(str(time.process_time_ns()))
        os.rename(sys.argv[1] + '.tmp', sys.argv[1])
        select.select([sys.stdin], [], [], \(lifetime))
        """
        try Data(source.utf8).write(to: script)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        child.arguments = ["-I", "-S", script.path, ready.path, "--password", cli.directory.appendingPathComponent("workspace/a/credential-secret").path, "--token=argument-secret", "https://example.test/url-secret"]
        child.currentDirectoryURL = cli.directory.appendingPathComponent(sharedCache ? "workspace/neutral" : "workspace/a")
        child.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path, "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path, "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path, "TEST_TOKEN": "environment-secret"]
        let input = Pipe()
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        addTeardownBlock {
            try input.fileHandleForWriting.close()
            if child.isRunning { child.waitUntilExit() }
        }
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: ready.path), child.isRunning, Date() < deadline { usleep(10_000) }
        let port = try XCTUnwrap(Int(String(contentsOf: ready, encoding: .utf8)))
        return (child, input, port)
    }

    func testContinuousActivityReportsWindowIntervalsAndSummary() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli)
        let base = ["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier)]
        let args = base + ["--samples", "3", "--interval-ms", "20"]
        let result = try cli.run(args + ["--json"])
        let doc = try result.jsonObject()
        let sampling = try XCTUnwrap(doc["sampling"] as? [String: Any])
        XCTAssertEqual(sampling["requestedSamples"] as? Int, 3)
        XCTAssertEqual(sampling["successfulSamples"] as? Int, 3)
        XCTAssertNotNil(sampling["startedAt"])
        XCTAssertNotNil(sampling["endedAt"])
        let samples = try XCTUnwrap(sampling["samples"] as? [[String: Any]])
        XCTAssertEqual(samples.count, 3)
        let intervals = try XCTUnwrap(sampling["intervals"] as? [[String: Any]])
        XCTAssertEqual(intervals.count, 2)
        for interval in intervals {
            XCTAssertEqual(interval["pid"] as? Int, Int(child.processIdentifier))
            XCTAssertNotNil(interval["startedAt"])
            XCTAssertGreaterThan(try XCTUnwrap(interval["elapsedNanoseconds"] as? Double), 0)
            XCTAssertNotNil(interval["rssDeltaBytes"])
            XCTAssertNotNil(interval["cpuPercent"])
        }
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        let short = try XCTUnwrap(summary["sampling"] as? [String: Any])
        XCTAssertEqual(short["requestedSamples"] as? Int, 3)
        XCTAssertEqual(short["successfulSamples"] as? Int, 3)
        XCTAssertNotNil(short["coverage"])
        XCTAssertNil(short["samples"])
        XCTAssertNil(short["intervals"])
        let query = try XCTUnwrap(summary["nextQuery"] as? [String])
        XCTAssertTrue(query.contains("--samples"))
        XCTAssertTrue(query.contains("--interval-ms"))
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("Window"))
        XCTAssertTrue(text.stdout.contains("CPU"))
        for secret in ["credential-secret", "argument-secret", "environment-secret", "url-secret"] {
            XCTAssertFalse((result.stdout + result.stderr + text.stdout + text.stderr).contains(secret))
        }
        let single = try cli.run(base + ["--samples", "1", "--interval-ms", "1", "--json"]).jsonObject()
        XCTAssertEqual(((single["sampling"] as? [String: Any])?["intervals"] as? [Any])?.count, 0)
        XCTAssertNil(try cli.run(base + ["--json"]).jsonObject()["sampling"])
    }

    func testSamplingPreservesEvidenceMemoryAndExitGaps() throws {
        let cli = try fixture()
        let (exiting, _, _) = try service(cli, name: "-exiting", lifetime: 1)
        let (surviving, _, _) = try service(cli, name: "-surviving")
        let args = ["system", "activity", "--root", "workspace", "--pid", String(exiting.processIdentifier),
                    "--pid", String(surviving.processIdentifier), "--samples", "3", "--interval-ms", "750"]
        let result = try cli.run(args + ["--json", "--strict"])
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.stderr, "")
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        let sampling = try XCTUnwrap(doc["sampling"] as? [String: Any])
        let frames = try XCTUnwrap(sampling["samples"] as? [[String: Any]])
        XCTAssertEqual(frames.count, 3)
        XCTAssertEqual((frames.first?["processes"] as? [Any])?.count, 2)
        XCTAssertEqual((frames.last?["processes"] as? [Any])?.count, 1)
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        let ids = evidence.compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(ids).count, ids.count)
        let byID = Dictionary(uniqueKeysWithValues: evidence.map { ($0["id"] as! String, $0) })
        for frame in frames {
            XCTAssertNotNil(frame["memory"])
            XCTAssertTrue((frame["observedAt"] as? String)?.contains(".") == true)
            for process in frame["processes"] as? [[String: Any]] ?? [] {
                for ref in process["evidenceRefs"] as? [String] ?? [] {
                    let item = try XCTUnwrap(byID[ref])
                    XCTAssertEqual(item["observedAt"] as? String, try XCTUnwrap(process["observedAt"] as? String))
                    if item["source"] as? String == "socket_descriptor" {
                        XCTAssertTrue((item["value"] as? String)?.contains("PID \(process["pid"]!) started") == true)
                    }
                }
            }
        }
        for interval in sampling["intervals"] as? [[String: Any]] ?? [] {
            if interval["pid"] as? Int == Int(surviving.processIdentifier) { XCTAssertNotNil(interval["cpuPercent"]) }
            if !(interval["gaps"] as? [Any] ?? []).isEmpty {
                XCTAssertNil(interval["cpuPercent"])
                XCTAssertNil(interval["rssDeltaBytes"])
                XCTAssertNil(interval["readBytesPerSecond"])
            }
        }
        let start = try XCTUnwrap(sampling["startedAt"] as? String)
        let end = try XCTUnwrap(sampling["endedAt"] as? String)
        XCTAssertTrue(start.contains("."))
        XCTAssertTrue(end.contains("."))
        XCTAssertNotEqual(start, end)
    }

    func testSamplingUnavailableRootDoesNotRepeat() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli)
        let result = try cli.run(["system", "activity", "--root", "missing", "--pid", String(child.processIdentifier),
                                  "--samples", "3", "--interval-ms", "100", "--json"])
        XCTAssertEqual(result.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        let sampling = try XCTUnwrap(doc["sampling"] as? [String: Any])
        XCTAssertEqual(sampling["requestedSamples"] as? Int, 3)
        XCTAssertEqual(sampling["successfulSamples"] as? Int, 0)
        XCTAssertEqual((sampling["samples"] as? [Any])?.count, 1)
        XCTAssertEqual((sampling["intervals"] as? [Any])?.count, 0)
    }

    func testSamplingOptionsRequireExplicitPositivePair() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli)
        let base = ["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier)]
        for options in [["--samples", "2"], ["--interval-ms", "1"], ["--samples", "0", "--interval-ms", "1"],
                        ["--samples", "-1", "--interval-ms", "1"], ["--samples", "1", "--interval-ms", "0"], ["--samples", "1", "--interval-ms", "-1"],
                        ["--samples", "999999999999999999999", "--interval-ms", "1"],
                        ["--samples", "1", "--interval-ms", "18446744073709551615"],
                        ["--samples", String(Int.max), "--interval-ms", "1"]] {
            XCTAssertEqual(try cli.run(base + options).status, 2)
        }
        let help = try cli.run(["system", "activity", "--help"])
        XCTAssertTrue(help.stdout.contains("--samples"))
        XCTAssertTrue(help.stdout.contains("--interval-ms"))
    }

    func testPortLifecyclePrivacyAndScope() throws {
        let cli = try fixture()
        let (child, input, port) = try service(cli)
        let args = ["system", "port", String(port), "--pid", String(child.processIdentifier)]
        let result = try cli.run(args + ["--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "system_port")
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        let bindings = try XCTUnwrap(doc["bindings"] as? [[String: Any]])
        XCTAssertEqual(bindings.count, 1)
        XCTAssertEqual(bindings.first?["address"] as? String, "127.0.0.1")
        XCTAssertEqual(bindings.first?["port"] as? Int, port)
        XCTAssertEqual(bindings.first?["pid"] as? Int, Int(child.processIdentifier))
        let processes = try XCTUnwrap(doc["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.first?["pid"] as? Int, Int(child.processIdentifier))
        XCTAssertNotNil(processes.first?["startedAt"])
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        XCTAssertTrue(evidence.contains { $0["source"] as? String == "socket_descriptor" && ($0["value"] as? String)?.contains("127.0.0.1:\(port)") == true })
        let ids = Set(evidence.compactMap { $0["id"] as? String })
        let bindingRefs = try XCTUnwrap(bindings.first?["evidenceRefs"] as? [String])
        XCTAssertFalse(bindingRefs.isEmpty)
        XCTAssertTrue(bindingRefs.allSatisfy(ids.contains))
        XCTAssertEqual((doc["scope"] as? [String: Any])?["pids"] as? [Int], [Int(child.processIdentifier)])
        XCTAssertTrue((doc["nextQuery"] as? [String] ?? []).contains("--pid"))
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        XCTAssertNil(summary["processes"])
        XCTAssertNil(summary["bindings"])
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("127.0.0.1"))
        for token in ["credential-secret", "argument-secret", "url-secret", "environment-secret"] {
            XCTAssertFalse((result.stdout + result.stderr + text.stdout + text.stderr).contains(token))
        }
        try input.fileHandleForWriting.close()
        child.waitUntilExit()
        let exited = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual((exited["bindings"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(exited["coverage"] as? String, "partial")
        let strict = try cli.run(args + ["--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)))
    }

    func testActivitySharedAttributionCountersAndClosedStartupScript() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli)
        let args = ["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier)]
        let result = try cli.run(args + ["--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "system_activity")
        XCTAssertNotNil(doc["memory"])
        let processes = try XCTUnwrap(doc["processes"] as? [[String: Any]])
        XCTAssertEqual(processes.count, 1)
        let process = try XCTUnwrap(processes.first)
        XCTAssertEqual(process["ownership"] as? String, "shared")
        XCTAssertEqual((process["projects"] as? [String])?.count, 2)
        XCTAssertNotNil(process["rssBytes"])
        XCTAssertNotNil(process["cpuNanoseconds"])
        XCTAssertEqual(process["automaticStopAllowed"] as? Bool, false)
        let refs = try XCTUnwrap(process["resourceReferences"] as? [String])
        XCTAssertTrue(refs.contains { $0.hasSuffix("/_npx/cache") })
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        XCTAssertTrue(evidence.contains { $0["source"] as? String == "startup_path" })
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("shared"))
        XCTAssertTrue(text.stdout.contains("read-only"))
        for token in ["credential-secret", "argument-secret", "url-secret", "environment-secret", "entry.py"] {
            XCTAssertFalse((result.stdout + result.stderr + text.stdout + text.stderr).contains(token))
        }
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        XCTAssertEqual((summary["summary"] as? [String: Any])?["processCount"] as? Int, 1)
        XCTAssertNil(summary["processes"])
        XCTAssertNil(summary["evidence"])
        let memory = try XCTUnwrap(summary["memory"] as? [String: Any])
        XCTAssertNotNil(memory["summary"])
        XCTAssertNil(memory["breakdown"])
        XCTAssertNil(memory["topProcesses"])
    }


    func testStartupCacheOutsideProjectsRetainsUseEvidence() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli, sharedCache: true)
        let result = try cli.run(["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier), "--json"])
        let doc = try result.jsonObject()
        let process = try XCTUnwrap((doc["processes"] as? [[String: Any]])?.first)
        let resources = try XCTUnwrap(process["resourceReferences"] as? [String])
        XCTAssertTrue(resources.contains { $0.hasSuffix("/workspace/_npx/cache") })
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        XCTAssertTrue(evidence.contains { $0["source"] as? String == "startup_path" && ($0["value"] as? String)?.hasSuffix("/workspace/_npx/cache") == true })
        XCTAssertEqual((doc["summary"] as? [String: Any])?["issueCount"] as? Int, (doc["findings"] as? [[String: Any]])?.count)
    }


    func testCPUCounterUsesNanoseconds() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli, burnCPU: true)
        let result = try cli.run(["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier), "--json"])
        let doc = try result.jsonObject()
        let process = try XCTUnwrap((doc["processes"] as? [[String: Any]])?.first)
        let observed = try XCTUnwrap(process["cpuNanoseconds"] as? Double)
        let independentlyMeasured = try XCTUnwrap(Double(String(contentsOf: cli.directory.appendingPathComponent("ready-cpu"), encoding: .utf8)))
        XCTAssertGreaterThan(observed, independentlyMeasured * 0.75)
        XCTAssertLessThan(observed, independentlyMeasured * 1.5)
    }


    // macOS process teardown can hang when the child is launched off the main actor.
    @MainActor
    func testExplicitResourceMatchingUsesSameProcessObservation() async throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli, sharedCache: true)
        let pointer = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("workspace/b").path, nil))
        defer { free(pointer) }
        let candidate = String(cString: pointer)
        let unmatched = cli.directory.appendingPathComponent("unmatched")
        try FileManager.default.createDirectory(at: unmatched, withIntermediateDirectories: false)
        let report = try await SystemResourceInspector().activity(root: cli.directory.appendingPathComponent("workspace").path,
            pids: [child.processIdentifier], resourceRoots: [candidate, unmatched.path])
        let process = try XCTUnwrap(report.processes?.first)
        XCTAssertTrue(process.resourceReferences.contains(candidate))
        XCTAssertFalse(process.resourceReferences.contains(unmatched.path))
        XCTAssertEqual(report.scope.pids, [child.processIdentifier])
        XCTAssertTrue(report.evidence?.contains { $0.source == "open_file" && $0.value == candidate } == true)
    }

    func testEscapingScriptLinkDoesNotAttributeExternalStartupPath() throws {
        let cli = try fixture()
        let (child, _, _) = try service(cli, sharedCache: true)
        // Moving the script after readiness exercises the missing-entry fallback through a live external link.
        let cache = cli.directory.appendingPathComponent("workspace/_npx/cache")
        let outside = cli.directory.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: cache, to: outside)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: outside)
        let result = try cli.run(["system", "activity", "--root", "workspace", "--pid", String(child.processIdentifier), "--json"])
        let doc = try result.jsonObject()
        let process = try XCTUnwrap((doc["processes"] as? [[String: Any]])?.first)
        XCTAssertEqual((process["resourceReferences"] as? [String])?.count, 0)
        XCTAssertFalse((doc["evidence"] as? [[String: Any]] ?? []).contains { $0["source"] as? String == "startup_path" })
        XCTAssertFalse(result.stdout.contains("entry.py"))
    }

    func testUnavailableRootAndUnmatchedTCPRemainExplicit() throws {
        let cli = try fixture()
        let (child, _, port) = try service(cli, udp: true)
        let pid = ["--pid", String(child.processIdentifier)]
        let noTCP = try cli.run(["system", "port", String(port)] + pid + ["--json"]).jsonObject()
        XCTAssertEqual((noTCP["bindings"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(noTCP["coverage"] as? String, "complete")
        let text = try cli.run(["system", "port", String(port)] + pid)
        XCTAssertTrue(text.stdout.contains("observation time"))
        let unavailable = try cli.run(["system", "activity", "--root", "missing"] + pid + ["--json"])
        XCTAssertEqual(unavailable.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(unavailable.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(doc["coverage"] as? String, "unavailable")
        XCTAssertEqual((doc["processes"] as? [[String: Any]])?.count, 0)
    }

    func testUDPAndValidationAndHelp() throws {
        let cli = try fixture()
        let (child, _, port) = try service(cli, udp: true)
        let pid = ["--pid", String(child.processIdentifier)]
        let doc = try cli.run(["system", "port", String(port), "--protocol", "udp"] + pid + ["--json"]).jsonObject()
        let binding = try XCTUnwrap((doc["bindings"] as? [[String: Any]])?.first)
        XCTAssertEqual(binding["state"] as? String, "bound")
        XCTAssertEqual(binding["protocol"] as? String, "udp")
        for args in [["system", "port", "0"], ["system", "port", "65536"], ["system", "port", "12", "--protocol", "http"], ["system", "activity", "--root", ".", "--pid", "0"], ["system", "activity"]] {
            XCTAssertEqual(try cli.run(args).status, 2)
        }
        for command in ["activity", "port"] {
            let help = try cli.run(["system", command, "--help"])
            XCTAssertEqual(help.status, 0)
            XCTAssertTrue(help.stdout.contains("--pid"))
            XCTAssertTrue(help.stdout.contains("--strict"))
        }
    }
}
