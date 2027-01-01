import Foundation
import XCTest
import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectEnvironmentCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }
    private func write(_ value: String, _ path: String, _ cli: CLIFixture, executable: Bool = false) throws {
        let url = cli.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }
    private func rows(_ doc: [String: Any], _ key: String) -> [[String: Any]] { doc[key] as? [[String: Any]] ?? [] }
    private func readiness(_ doc: [String: Any]) -> String? { (doc["summary"] as? [String: Any])?["readiness"] as? String }

    func testPythonSeparatesDeclarationVirtualEnvironmentAndInvocationWithoutExecution() throws {
        let cli = try fixture()
        try write("[project]\nname='demo'", "project/pyproject.toml", cli)
        try write("3.12", "project/.python-version", cli)
        try write("version = 3.12.4\nhome = test-secret-token", "project/.venv/pyvenv.cfg", cli)
        try write("#!/bin/sh\n: > side-effect", "project/.venv/bin/python3", cli, executable: true)
        try write("#!/bin/sh\n: > side-effect", "other/python3", cli, executable: true)
        // Only the two fixture interpreters participate in command resolution.
        // A blocked host interpreter would introduce a real metadata gap.
        let projectPath = ["PATH": "project/.venv/bin:other"]
        let other = try cli.run(["project", "doctor", "project", "--json"], environment: ["PATH": "other"]).jsonObject()
        XCTAssertEqual(readiness(other), "unknown")
        XCTAssertTrue(rows(other, "evidence").contains { $0["value"] as? String == "3.12.4" })
        let recommendation = try XCTUnwrap(rows(other, "findings").first { $0["suggestedAction"] as? String == "select_project_interpreter" })
        let recommendationRefs = recommendation["evidenceRefs"] as? [String] ?? []
        XCTAssertTrue(rows(other, "evidence").contains {
            recommendationRefs.contains($0["id"] as? String ?? "") && $0["basis"] as? String == "observed"
                && ($0["source"] as? String)?.hasSuffix("/.venv/bin/python3") == true
        })
        try write("#!/bin/sh\n: > side-effect", "project/.venv/bin/python", cli, executable: true)
        let python = try cli.run(["project", "why", "project", "--tool", "python", "--json"], environment: projectPath).jsonObject()
        XCTAssertEqual(readiness(python), "checks_passed")
        let local = try cli.run(["project", "doctor", "project", "--json"], environment: projectPath).jsonObject()
        XCTAssertEqual(readiness(local), "checks_passed")
        try write("3.11", "project/.python-version", cli)
        let mismatch = try cli.run(["project", "doctor", "project", "--json"], environment: projectPath).jsonObject()
        XCTAssertEqual(readiness(mismatch), "blocked")
        XCTAssertTrue(rows(mismatch, "findings").contains { $0["code"] as? String == "runtime_version_mismatch" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("side-effect").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(String(describing: local).contains("test-secret-token"))
    }

    func testNodePrefixConflictComplexRangesAndLockAreDistinctFacts() throws {
        let cli = try fixture()
        try write("{\"engines\":{\"node\":\"22.1\"}}", "project/package.json", cli)
        try write("20", "project/.nvmrc", cli)
        try write("test-secret-token", "project/package-lock.json", cli)
        let conflict = try cli.run(["project", "doctor", "project", "--json"], environment: ["PATH": "absent:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        let missing = try ProjectEnvironmentInspector().inspect(path: cli.directory.appendingPathComponent("project").path,
            tool: "node", searchPath: cli.directory.appendingPathComponent("absent").path, currentDirectory: cli.directory.path)
        XCTAssertEqual(missing.summary.readiness, "blocked")
        XCTAssertTrue(rows(conflict, "gaps").contains { $0["code"] as? String == "conflicting_requirements" })
        XCTAssertTrue((missing.findings ?? []).contains { $0.code == "required_tool_missing" })
        XCTAssertTrue(rows(conflict, "evidence").contains { ($0["source"] as? String)?.hasSuffix("package-lock.json") == true && $0["value"] as? String == "npm lockfile present; installation unverified" })
        try write("22", "project/.nvmrc", cli)
        let compatible = try cli.run(["project", "doctor", "project", "--json"], environment: ["PATH": "absent:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        XCTAssertFalse(rows(compatible, "gaps").contains { $0["code"] as? String == "conflicting_requirements" })
        try write("{\"engines\":{\"node\":\">=22 || test-secret-token\"}}", "project/package.json", cli)
        let range = try cli.run(["project", "doctor", "project", "--json"], environment: ["PATH": "absent:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        XCTAssertTrue(rows(range, "gaps").contains { $0["code"] as? String == "requirement_unverified" })
        XCTAssertFalse(String(describing: range).contains("test-secret-token"))
    }

    func testWhyPreservesPATHOrderEmptyRelativeBrokenAndShadowedCandidates() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", cli)
        try write("#!/bin/sh\ntouch side-effect", "sweeppkg-fixture-tool", cli, executable: true)
        try write("#!/bin/sh\ntouch side-effect", "second/sweeppkg-fixture-tool", cli, executable: true)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("broken"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("broken/sweeppkg-fixture-tool").path, withDestinationPath: "missing")
        let first = try cli.run(["project", "why", "project", "--tool", "sweeppkg-fixture-tool", "--json"], environment: ["PATH": "broken::second:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        let tools = rows(first, "tools")
        let candidates = tools.first?["candidates"] as? [[String: Any]] ?? []
        XCTAssertEqual(candidates.map { $0["status"] as? String }, ["broken_link", "selected", "shadowed"])
        XCTAssertEqual((tools.first?["searchPath"] as? [String])?.count, 7)
        let second = try cli.run(["project", "why", "project", "--tool", "sweeppkg-fixture-tool", "--json"], environment: ["PATH": "second::/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        XCTAssertNotEqual(rows(first, "tools").first?["selectedPath"] as? String, rows(second, "tools").first?["selectedPath"] as? String)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("side-effect").path))
        XCTAssertEqual(try cli.run(["project", "why", "project", "--tool", "node; echo secret"]).status, 2)
    }

    func testMixedSwiftRustDynamicAndExternalDeclarationsRemainUnknownAndPrivate() throws {
        let cli = try fixture()
        try write("// swift-tools-version: 6.0\n fatalError(\"test-secret-token\")", "project/Package.swift", cli)
        try write("[package]\nname='demo'\nversion='1.0.0'", "project/Cargo.toml", cli)
        try write("[toolchain]\nchannel = \"stable\"", "project/rust-toolchain.toml", cli)
        try write("#!/bin/sh\nexit 99", "bin/swift", cli, executable: true)
        try write("#!/bin/sh\nexit 99", "bin/rustc", cli, executable: true)
        let doc = try cli.run(["project", "doctor", "project", "--json"], environment: ["PATH": "bin:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        XCTAssertEqual(rows(doc, "tools").compactMap { $0["name"] as? String }, ["rustc", "swift"])
        XCTAssertEqual(readiness(doc), "unknown")
        XCTAssertTrue(rows(doc, "evidence").contains { $0["value"] as? String == "6.0" })
        XCTAssertTrue(rows(doc, "evidence").contains { $0["value"] as? String == "stable" })
        XCTAssertFalse(String(describing: doc).contains("test-secret-token"))
        try write("test-secret-token", "outside", cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("project/rust-toolchain").path, withDestinationPath: "../outside")
        let strict = try cli.run(["project", "doctor", "project", "--strict", "--json"], environment: ["PATH": "bin:/usr/bin:/bin:/usr/sbin:/sbin"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertFalse(strict.stdout.contains("test-secret-token") || strict.stderr.contains("test-secret-token"))
    }

    func testSummaryTextStrictMissingScopeAndEvidenceReferences() throws {
        let cli = try fixture()
        try write("[project]\nname='demo'", "project/pyproject.toml", cli)
        try write("3.11", "project/.python-version", cli)
        try write("version = 3.12.4", "project/.venv/pyvenv.cfg", cli)
        try write("#!/bin/sh\nexit 99", "project/.venv/bin/python3", cli, executable: true)
        let args = ["project", "doctor", "project"]
        let full = try cli.run(args + ["--json"], environment: ["PATH": "project/.venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        let short = try cli.run(args + ["--summary", "--json"], environment: ["PATH": "project/.venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"]).jsonObject()
        XCTAssertEqual(full["summary"] as? NSDictionary, short["summary"] as? NSDictionary)
        XCTAssertEqual(full["scope"] as? NSDictionary, short["scope"] as? NSDictionary)
        XCTAssertEqual(full["coverage"] as? String, short["coverage"] as? String)
        XCTAssertEqual(short["blockerCodes"] as? [String], ["runtime_version_mismatch"])
        for key in ["tools", "evidence", "findings", "projects"] { XCTAssertNil(short[key]) }
        XCTAssertNotNil(short["nextQuery"])
        let ids = Set(rows(full, "evidence").compactMap { $0["id"] as? String })
        for finding in rows(full, "findings") { XCTAssertTrue(Set(finding["evidenceRefs"] as? [String] ?? []).isSubset(of: ids)) }
        let text = try cli.run(args, environment: ["PATH": "project/.venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"])
        XCTAssertTrue(text.stdout.contains("blocked") && text.stdout.contains("runtime_version_mismatch"))
        XCTAssertEqual(text.stderr, "")
        XCTAssertEqual(try cli.run(["project", "doctor", "missing", "--json"]).status, 1)
        XCTAssertEqual(try cli.run(args + ["--root", "absent", "--json"]).status, 2)
        XCTAssertEqual(try cli.run(["project", "why", "--tool", "../node"]).status, 2)
    }
    func testUnknownPrecisionDuplicateVersionUnrelatedToolAndIssueCount() throws {
        let cli = try fixture()
        try write("[project]\nname='demo'", "project/pyproject.toml", cli)
        try write("3.12.5", "project/.python-version", cli)
        try write("version = 3.12", "project/.venv/pyvenv.cfg", cli)
        try write("#!/bin/sh\nexit 99", "project/.venv/bin/python3", cli, executable: true)
        let env = ["PATH": "project/.venv/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        let prefix = try cli.run(["project", "doctor", "project", "--json"], environment: env).jsonObject()
        XCTAssertEqual(readiness(prefix), "unknown")
        XCTAssertFalse(rows(prefix, "findings").contains { $0["code"] as? String == "runtime_version_mismatch" })
        try write("version = 3.12.5\nversion = latest", "project/.venv/pyvenv.cfg", cli)
        let duplicate = try cli.run(["project", "doctor", "project", "--json"], environment: env).jsonObject()
        XCTAssertEqual(readiness(duplicate), "unknown")
        try write("version = 3.12.5", "project/.venv/pyvenv.cfg", cli)
        let other = try cli.run(["project", "doctor", "project", "--json"]).jsonObject()
        XCTAssertEqual((other["summary"] as? [String: Any])?["issueCount"] as? Int, rows(other, "findings").count)
        let absent = try cli.run(["project", "why", "project", "--tool", "sweeppkg-fixture-missing-runtime", "--json"]).jsonObject()
        XCTAssertEqual(readiness(absent), "unknown")
        XCTAssertFalse(rows(absent, "findings").contains { $0["code"] as? String == "required_tool_missing" })
        XCTAssertTrue(rows(absent, "findings").contains { $0["code"] as? String == "command_not_found" })
    }

    func testRequiredMissingRuntimeUsesResolvedEvidenceAndNoUnrelatedLanguageFacts() throws {
        let cli = try fixture()
        try write("{\"engines\":{\"node\":\"22\"}}", "project/package.json", cli)
        try write("[project]\nname='demo'", "project/pyproject.toml", cli)
        try write("3.12", "project/.python-version", cli)
        let doc = try ProjectEnvironmentInspector().inspect(path: cli.directory.appendingPathComponent("project").path,
            tool: "node", searchPath: cli.directory.appendingPathComponent("absent").path,
            currentDirectory: cli.directory.path)
        XCTAssertEqual(doc.summary.readiness, "blocked")
        let finding = try XCTUnwrap(doc.findings?.first { $0.code == "required_tool_missing" })
        let refs = (doc.evidence ?? []).filter { finding.evidenceRefs.contains($0.id) }
        XCTAssertTrue(refs.contains { $0.basis == "resolved" })
        XCTAssertFalse(refs.contains { $0.source.hasSuffix("pyproject.toml") || $0.source.hasSuffix(".python-version") })
    }

    func testLinkedParentSearchSemanticsAndNoncandidatePATHPrivacy() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", cli)
        try write("#!/bin/sh\nexit 99", "physical/sweeppkg-path-tool", cli, executable: true)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("physical/child"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("alias").path, withDestinationPath: "physical/child")
        let result = try cli.run(["project", "why", "project", "--tool", "sweeppkg-path-tool", "--json"],
            environment: ["PATH": "unmatched-test-secret-token:alias/..:/usr/bin:/bin:/usr/sbin:/sbin"])
        let doc = try result.jsonObject()
        XCTAssertTrue((rows(doc, "tools").first?["selectedPath"] as? String)?.hasSuffix("/alias/../sweeppkg-path-tool") == true)
        XCTAssertFalse(result.stdout.contains("unmatched-test-secret-token"))
        XCTAssertEqual((rows(doc, "tools").first?["searchPath"] as? [String])?.first, "<no candidate>")
    }

    func testLinkedAndSpecialConfigurationIsNotReadOrExecuted() throws {
        let cli = try fixture()
        try write("[project]\nname='demo'", "project/pyproject.toml", cli)
        try write("3.12", "project/.python-version", cli)
        try write("version = 3.12.5\nhome = test-secret-token", "external/pyvenv.cfg", cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("project/.venv").path, withDestinationPath: "../external")
        let linked = try cli.run(["project", "doctor", "project", "--strict", "--json"])
        XCTAssertEqual(linked.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(linked.stdout.utf8)) as? [String: Any])
        XCTAssertTrue(rows(doc, "gaps").contains { $0["code"] as? String == "configuration_read_failed" })
        XCTAssertFalse(rows(doc, "evidence").contains { $0["value"] as? String == "3.12.5" })
        XCTAssertFalse(linked.stdout.contains("test-secret-token") || linked.stderr.contains("test-secret-token"))
        try write("{}", "node-project/package.json", cli)
        XCTAssertEqual(mkfifo(cli.directory.appendingPathComponent("node-project/.nvmrc").path, 0o600), 0)
        let fifo = try cli.run(["project", "doctor", "node-project", "--json"])
        XCTAssertEqual(fifo.status, 0)
        XCTAssertTrue(rows(try fifo.jsonObject(), "gaps").contains { $0["code"] as? String == "configuration_read_failed" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testReportsAreDeterministicAndCommandsHaveHelpAndCompletion() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", cli)
        var first = try cli.run(["project", "doctor", "project", "--json"]).jsonObject()
        var second = try cli.run(["project", "doctor", "project", "--json"]).jsonObject()
        first.removeValue(forKey: "generatedAt")
        second.removeValue(forKey: "generatedAt")
        XCTAssertEqual(first as NSDictionary, second as NSDictionary)
        for command in ["why", "doctor"] {
            let help = try cli.run(["project", command, "--help"])
            XCTAssertEqual(help.status, 0)
            XCTAssertTrue(help.stdout.contains("--strict") && help.stdout.contains("--summary") && help.stdout.contains("--root"))
        }
        for shell in ["bash", "zsh", "fish"] {
            let completion = try cli.run(["completion", shell])
            XCTAssertEqual(completion.status, 0)
            XCTAssertTrue(completion.stdout.contains("why") && completion.stdout.contains("doctor"))
        }
    }

}
