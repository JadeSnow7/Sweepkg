import Foundation
import XCTest
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectInspectCommandTests: XCTestCase {
    private func resolved(_ url: URL) throws -> String {
        let pointer = try XCTUnwrap(realpath(url.path, nil))
        defer { free(pointer) }
        return String(cString: pointer)
    }
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }

    private func write(_ contents: String, _ path: String, in cli: CLIFixture) throws {
        let url = cli.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    func testEmptyOrdinaryAndRepositoryDirectoriesRemainUnrecognized() throws {
        let cli = try fixture()
        try write("ordinary", "plain/readme.txt", in: cli)
        try write("ref: refs/heads/main\n", "repo/.git/HEAD", in: cli)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("empty"), withIntermediateDirectories: false)
        for name in ["empty", "plain", "repo"] {
            let doc = try cli.run(["project", "inspect", name, "--json"]).jsonObject()
            XCTAssertEqual(doc["projectState"] as? String, "unrecognized")
            XCTAssertEqual(doc["coverage"] as? String, "complete")
            let summary = try XCTUnwrap(doc["summary"] as? [String: Any])
            XCTAssertEqual(summary["readiness"] as? String, "unknown")
            let findings = try XCTUnwrap(doc["findings"] as? [[String: Any]])
            XCTAssertEqual(findings.first?["suggestedAction"] as? String, "specify_project_directory")
            if name == "repo" {
                let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
                XCTAssertEqual(projects.first?["repositoryRoot"] as? String, try resolved(cli.directory.appendingPathComponent("repo")))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testFourEcosystemsHaveResolvableEvidenceWithoutExecutingConfiguration() throws {
        let cli = try fixture()
        let project = "中文 project ' ; $(touch injected)"
        try write("// swift-tools-version: 6.0\nimport Foundation\ntry! Data().write(to: URL(fileURLWithPath: \"side-effect\"))", project + "/Package.swift", in: cli)
        try write("[package]\nname='demo'\nversion='1.0.0'\nbuild='malicious.sh'", project + "/Cargo.toml", in: cli)
        try write("{\"scripts\":{\"postinstall\":\"touch side-effect\"}}", project + "/package.json", in: cli)
        try write("[project]\nname='demo'\n[build-system]\nbuild-backend='malicious'", project + "/pyproject.toml", in: cli)
        try write("do-not-return-test-token", project + "/.env", in: cli)
        let result = try cli.run(["project", "inspect", project, "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        XCTAssertEqual(doc["kind"] as? String, "project_inspect")
        XCTAssertEqual(doc["coverage"] as? String, "complete")
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 1)
        XCTAssertEqual(projects.first?["ecosystems"] as? [String], ["node", "python", "rust", "swift"])
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        XCTAssertEqual(evidence.count, 4)
        let ids = evidence.compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(ids).count, evidence.count)
        XCTAssertEqual(Set(projects.first?["evidenceRefs"] as? [String] ?? []), Set(ids))
        XCTAssertEqual(Set(evidence.compactMap { ($0["source"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }), Set(["Package.swift", "Cargo.toml", "package.json", "pyproject.toml"]))
        XCTAssertFalse(result.stdout.contains("do-not-return-test-token"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("side-effect").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("injected").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testSummaryTextAndJSONKeepCoverageCountsAndNextQuery() throws {
        let cli = try fixture()
        try write("{}", "web/package.json", in: cli)
        let full = try cli.run(["project", "inspect", "web", "--json"]).jsonObject()
        let summary = try cli.run(["project", "inspect", "web", "--summary", "--json"]).jsonObject()
        for field in ["scope", "summary"] {
            XCTAssertEqual(full[field] as? NSDictionary, summary[field] as? NSDictionary)
        }
        XCTAssertEqual(full["coverage"] as? String, summary["coverage"] as? String)
        XCTAssertEqual(full["projectState"] as? String, summary["projectState"] as? String)
        for field in ["projects", "findings", "evidence"] { XCTAssertNil(summary[field]) }
        XCTAssertNotNil(summary["gaps"])
        XCTAssertNotNil(summary["blockerCodes"])
        XCTAssertEqual(full["nextQuery"] as? [String], summary["nextQuery"] as? [String])
        for flags in [[], ["--summary"]] {
            let text = try cli.run(["project", "inspect", "web"] + flags)
            XCTAssertEqual(text.status, 0, text.stderr)
            XCTAssertEqual(text.stderr, "")
            XCTAssertTrue(text.stdout.contains("recognized") && text.stdout.contains("complete") && text.stdout.contains("Next query"))
        }
        let help = try cli.run(["project", "inspect", "--help"])
        XCTAssertEqual(help.status, 0)
        XCTAssertTrue(help.stdout.contains("--root") && help.stdout.contains("--strict") && help.stdout.contains("--summary"))
        for shell in ["bash", "zsh", "fish"] {
            let completion = try cli.run(["completion", shell])
            XCTAssertEqual(completion.status, 0)
            XCTAssertTrue(completion.stdout.contains("project") && completion.stdout.contains("inspect"))
        }
    }

    func testExternalMarkerLinksAndSpecialFilesAreNotRead() throws {
        let cli = try fixture()
        try write("{\"token\":\"outside-secret-token\"}", "outside/package.json", in: cli)
        let project = cli.directory.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(atPath: project.appendingPathComponent("package.json").path, withDestinationPath: "../outside/package.json")
        XCTAssertEqual(mkfifo(project.appendingPathComponent("Cargo.toml").path, 0o600), 0)
        let result = try cli.run(["project", "inspect", "project", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["projectState"] as? String, "unrecognized")
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        let gaps = try XCTUnwrap(doc["gaps"] as? [[String: Any]])
        XCTAssertEqual(gaps.first?["code"] as? String, "marker_not_regular")
        XCTAssertFalse(result.stdout.contains("outside-secret-token"))
        let strict = try cli.run(["project", "inspect", "project", "--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)) as? [String: Any])?["coverage"] as? String, "partial")
        try FileManager.default.createSymbolicLink(atPath: project.appendingPathComponent("escape").path, withDestinationPath: "../outside")
        XCTAssertEqual(try cli.run(["project", "inspect", "project/escape", "--root", "project", "--json"]).status, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testInvalidMissingAndFileInputsHaveDistinctExitCodes() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", in: cli)
        XCTAssertEqual(try cli.run(["project", "inspect", "missing", "--json"]).status, 1)
        XCTAssertEqual(try cli.run(["project", "inspect", "project/package.json", "--json"]).status, 1)
        XCTAssertEqual(try cli.run(["project", "inspect", "project", "--root", "missing", "--json"]).status, 2)
        XCTAssertEqual(try cli.run(["project", "inspect", "--invalid-option"]).status, 2)
    }

    func testEmptyInputsAreRejectedAndUnavailableReportPreservesRoot() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", in: cli)
        XCTAssertEqual(try cli.run(["project", "inspect", "", "--json"]).status, 2)
        XCTAssertEqual(try cli.run(["project", "inspect", "project", "--root", "", "--json"]).status, 2)
        let result = try cli.run(["project", "inspect", "project/missing", "--root", "project", "--json"])
        XCTAssertEqual(result.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any])
        XCTAssertEqual((doc["gaps"] as? [[String: Any]])?.first?["code"] as? String, "path_not_found")
        let query = try XCTUnwrap(doc["nextQuery"] as? [String])
        XCTAssertTrue(query.contains("--root"))
    }

    func testNestedRepositoryUsesNearestMetadataAndKeepsItsEvidence() throws {
        let cli = try fixture()
        try write("ref: refs/heads/outer\n", "outer/.git/HEAD", in: cli)
        try write("ref: refs/heads/inner\n", "outer/inner/.git/HEAD", in: cli)
        try write("{}", "outer/inner/package.json", in: cli)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("outer/inner/src"), withIntermediateDirectories: false)
        let doc = try cli.run(["project", "inspect", "outer/inner/src", "--root", "outer", "--json"]).jsonObject()
        let project = try XCTUnwrap((doc["projects"] as? [[String: Any]])?.first)
        XCTAssertEqual(project["repositoryRoot"] as? String, try resolved(cli.directory.appendingPathComponent("outer/inner")))
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        let repository = try XCTUnwrap(evidence.first { ($0["source"] as? String)?.hasSuffix("inner/.git") == true })
        XCTAssertTrue((project["evidenceRefs"] as? [String] ?? []).contains(try XCTUnwrap(repository["id"] as? String)))
    }

    func testUnreadableManifestAndDirectoryHaveReadGaps() throws {
        let cli = try fixture()
        try write("{}", "project/package.json", in: cli)
        let marker = cli.directory.appendingPathComponent("project/package.json")
        let project = cli.directory.appendingPathComponent("project")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: project.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: marker.path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: marker.path)
        let manifest = try cli.run(["project", "inspect", "project", "--json"]).jsonObject()
        XCTAssertEqual((manifest["gaps"] as? [[String: Any]])?.first?["code"] as? String, "manifest_read_failed")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: project.path)
        let blocked = try cli.run(["project", "inspect", "project", "--json"])
        XCTAssertEqual(blocked.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(blocked.stdout.utf8)) as? [String: Any])
        XCTAssertEqual((doc["gaps"] as? [[String: Any]])?.first?["code"] as? String, "path_access_denied")
    }

    func testOversizedManifestHasReadGapWithoutExposingContents() throws {
        let cli = try fixture()
        try write(String(repeating: "x", count: 1_048_577), "project/package.json", in: cli)
        let doc = try cli.run(["project", "inspect", "project", "--json"]).jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertEqual((doc["gaps"] as? [[String: Any]])?.first?["code"] as? String, "manifest_read_failed")
    }

    func testRequirementsMarkerAndBrokenManifestRetainIndependentFacts() throws {
        let cli = try fixture()
        try write("not-json-test-token", "mixed/package.json", in: cli)
        try write("example==1.0", "mixed/requirements.txt", in: cli)
        let result = try cli.run(["project", "inspect", "mixed", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertEqual((doc["projects"] as? [[String: Any]])?.first?["ecosystems"] as? [String], ["node", "python"])
        XCTAssertEqual((doc["gaps"] as? [[String: Any]])?.first?["code"] as? String, "manifest_parse_failed")
        XCTAssertFalse(result.stdout.contains("not-json-test-token"))
    }

    func testMalformedParentWorkspaceKeepsNearestProjectAndReportsGap() throws {
        let cli = try fixture()
        try write("broken-parent-test-token", "workspace/package.json", in: cli)
        try write("[project]\nname='api'", "workspace/apps/api/pyproject.toml", in: cli)
        let result = try cli.run(["project", "inspect", "workspace/apps/api", "--root", "workspace", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["projectState"] as? String, "recognized")
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        let project = try XCTUnwrap((doc["projects"] as? [[String: Any]])?.first)
        XCTAssertEqual(project["ecosystems"] as? [String], ["python"])
        XCTAssertNil(project["workspaceRoot"])
        XCTAssertEqual((doc["gaps"] as? [[String: Any]])?.first?["code"] as? String, "manifest_parse_failed")
        XCTAssertFalse(result.stdout.contains("broken-parent-test-token"))
    }

    func testNearestProjectHonorsExplicitBoundaryAndDefaultStart() throws {
        let cli = try CLIFixture()
        defer { try? FileManager.default.removeItem(at: cli.directory) }
        let root = cli.directory.appendingPathComponent("workspace")
        let nested = root.appendingPathComponent("apps/api")
        try FileManager.default.createDirectory(at: nested.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("{\"workspaces\":[\"apps/*\"]}".utf8).write(to: root.appendingPathComponent("package.json"))
        try Data("[project]\nname = 'api'\n".utf8).write(to: nested.appendingPathComponent("pyproject.toml"))
        let outside = cli.directory.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let secret = "test-sensitive-outside-marker"
        try Data("{\"secret\":\"\(secret)\"}".utf8).write(to: outside.appendingPathComponent("package.json"))

        let plain = try cli.run(["project", "inspect", "workspace/apps/api/src"])
        XCTAssertEqual(plain.status, 0, plain.stderr)
        let boundedResult = try cli.run(["project", "inspect", "workspace/apps/api/src", "--root", "workspace", "--json"])
        let bounded = try boundedResult.jsonObject()
        XCTAssertEqual(bounded["projectState"] as? String, "recognized")
        let projects = try XCTUnwrap(bounded["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 1)
        XCTAssertEqual(projects.first?["root"] as? String, try resolved(nested))
        XCTAssertEqual(projects.first?["ecosystems"] as? [String], ["python"])
        XCTAssertEqual(projects.first?["workspaceRoot"] as? String, try resolved(root))
        let local = try cli.run(["project", "inspect", "workspace/apps/api/src", "--json"]).jsonObject()
        XCTAssertEqual(local["projectState"] as? String, "unrecognized")
        let refused = try cli.run(["project", "inspect", "outside", "--root", "workspace", "--json"])
        XCTAssertEqual(refused.status, 2)
        XCTAssertFalse(boundedResult.stdout.contains(secret))
        XCTAssertFalse(refused.stdout.contains(secret) || refused.stderr.contains(secret))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }
}
