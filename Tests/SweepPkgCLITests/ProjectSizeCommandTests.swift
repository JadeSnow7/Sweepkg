import Foundation
import XCTest
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectSizeCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }

    private func write(_ text: String, _ path: String, in cli: CLIFixture) throws {
        let url = cli.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testSizeKeepsHardlinkSourcesCategoriesAndSubprojects() throws {
        let cli = try fixture()
        try write("{}", "项目/package.json", in: cli)
        try write("[project]\nname='child'", "项目/apps/child/pyproject.toml", in: cli)
        try write(String(repeating: "a", count: 65536), "项目/dist/output", in: cli)
        try write("{}", "项目/node_modules/nested/node_modules/pkg/package.json", in: cli)
        try write("opaque", "项目/notes.bin", in: cli)
        try write("source", "项目/src/app.swift", in: cli)
        let artifact = cli.directory.appendingPathComponent("项目/dist/output")
        let cache = cli.directory.appendingPathComponent("项目/.npm/_cacache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: artifact, to: cache.appendingPathComponent("copy"))
        try write(String(repeating: "x", count: 100000), ".sweep-test-home/.cache/unrelated", in: cli)
        let result = try cli.run(["project", "size", "项目", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "project_size")
        XCTAssertEqual(doc["schemaVersion"] as? Int, 2)
        let summary = try XCTUnwrap(doc["summary"] as? [String: Any])
        XCTAssertEqual(summary["projectCount"] as? Int, 2)
        XCTAssertEqual(summary["fileCount"] as? Int, 6)
        let accounting = try XCTUnwrap(doc["spaceAccounting"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(accounting["pathBytes"] as? Int64), try XCTUnwrap(accounting["footprintBytes"] as? Int64))
        XCTAssertEqual(accounting["measurementComplete"] as? Bool, true)
        XCTAssertNil(accounting["estimatedImmediateReclaimBytes"])
        let resources = try XCTUnwrap(doc["resources"] as? [[String: Any]])
        XCTAssertEqual(Set(resources.compactMap { $0["category"] as? String }), Set(["source", "dependency", "artifact", "cache", "unknown"]))
        let files = try XCTUnwrap(doc["sharedFiles"] as? [[String: Any]])
        XCTAssertEqual(files.count, 1)
        let sources = try XCTUnwrap(files.first?["sources"] as? [[String: Any]])
        XCTAssertEqual(Set(sources.compactMap { $0["category"] as? String }), Set(["artifact", "cache"]))
        XCTAssertFalse(result.stdout.contains("unrelated"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testSizeNearestRootSummaryTextAndErrors() throws {
        let cli = try fixture()
        try write("{}", "workspace/package.json", in: cli)
        try write("[package]\nname='child'", "workspace/child/Cargo.toml", in: cli)
        try write("fn main() {}", "workspace/child/src/main.rs", in: cli)
        try write("unrelated", "workspace/sibling/file", in: cli)
        let args = ["project", "size", "workspace/child/src", "--root", "workspace"]
        let doc = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertTrue((doc["scanRoot"] as? String)?.hasSuffix("/workspace/child") == true)
        XCTAssertFalse(String(describing: doc).contains("sibling"))
        let short = try cli.run(args + ["--summary", "--json"]).jsonObject()
        for key in ["resources", "projects", "sharedFiles", "evidence", "findings"] { XCTAssertNil(short[key]) }
        for key in ["scope", "coverage", "gaps", "summary", "spaceAccounting", "blockerCodes", "nextQuery"] { XCTAssertNotNil(short[key]) }
        XCTAssertEqual(short["nextQuery"] as? [String], doc["nextQuery"] as? [String])
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("Footprint"))
        XCTAssertTrue(text.stdout.contains("Next query"))
        XCTAssertEqual(try cli.run(["project", "size", "workspace", "--root", "workspace/child"]).status, 2)
        let missing = try cli.run(["project", "size", "missing", "--json"])
        XCTAssertEqual(missing.status, 1)
        let missingDoc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(missing.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(missingDoc["coverage"] as? String, "unavailable")
        let help = try cli.run(["project", "size", "--help"])
        XCTAssertTrue(help.stdout.contains("--root"))
        XCTAssertTrue(help.stdout.contains("--strict"))
    }

    func testUnreadableDirectoryAndExternalLinksStayExplicit() throws {
        let cli = try fixture()
        try write("private", "outside/secret", in: cli)
        try write("hidden", "workspace/denied/file", in: cli)
        let denied = cli.directory.appendingPathComponent("workspace/denied")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: denied.path)
        defer { _ = chmod(denied.path, 0o700) }
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("workspace/external").path, withDestinationPath: "../outside")
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("workspace/loop").path, withDestinationPath: ".")
        let result = try cli.run(["project", "size", "workspace", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        let gaps = try XCTUnwrap(doc["gaps"] as? [[String: Any]])
        XCTAssertTrue(gaps.contains { $0["code"] as? String == "directory_access_denied" })
        XCTAssertTrue(gaps.contains { $0["code"] as? String == "directory_link_skipped" })
        XCTAssertFalse(result.stdout.contains("secret"))
        let accounting = try XCTUnwrap(doc["spaceAccounting"] as? [String: Any])
        XCTAssertEqual(accounting["measurementComplete"] as? Bool, false)
        XCTAssertNil(accounting["stableFootprintBytes"])
        let strict = try cli.run(["project", "size", "workspace", "--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)))
        XCTAssertTrue(try cli.run(["project", "size", "workspace"]).stdout.contains("Gap"))
    }
    private func git(_ arguments: [String], directory: URL, cli: CLIFixture) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments
        process.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
            "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
            "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path,
            "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path,
            "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_TERMINAL_PROMPT": "0",
            "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.test",
            "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.test"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: data, as: UTF8.self))
    }

    func testRealWorktreeMetadataAndNearestScanDoNotIncludeSibling() throws {
        let cli = try fixture()
        try write("{}", "workspace/main/package.json", in: cli)
        let main = cli.directory.appendingPathComponent("workspace/main")
        try git(["init", "-b", "main"], directory: main, cli: cli)
        try git(["add", "package.json"], directory: main, cli: cli)
        try git(["commit", "-m", "fixture"], directory: main, cli: cli)
        let pointer = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("workspace").path, nil))
        defer { free(pointer) }
        let workspace = URL(fileURLWithPath: String(cString: pointer))
        let linked = workspace.appendingPathComponent("linked")
        try git(["worktree", "add", "-b", "linked", linked.path], directory: main, cli: cli)
        try write("[project]\nname='api'", "workspace/linked/apps/api/pyproject.toml", in: cli)
        try write("source", "workspace/linked/apps/api/src/main.py", in: cli)
        try write("sibling", "workspace/main/sibling-only", in: cli)
        try cli.script("git", "exit 99")
        let args = ["project", "size", "workspace/linked", "--root", "workspace", "--json"]
        let result = try cli.run(args)
        let doc = try result.jsonObject()
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 2)
        for project in projects {
            XCTAssertEqual(project["repositoryRoot"] as? String, workspace.appendingPathComponent("main").path)
            XCTAssertEqual(project["worktreeRoot"] as? String, linked.path)
        }
        XCTAssertFalse(result.stdout.contains("sibling-only"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        let ids = Set(evidence.compactMap { $0["id"] as? String })
        for item in projects + (doc["resources"] as? [[String: Any]] ?? []) + (doc["sharedFiles"] as? [[String: Any]] ?? []) {
            let refs = try XCTUnwrap(item["evidenceRefs"] as? [String])
            XCTAssertFalse(refs.isEmpty)
            XCTAssertTrue(refs.allSatisfy(ids.contains))
        }
    }

    func testEmptyWorkspaceHasStableOccupancyAndSummaryParity() throws {
        let cli = try fixture()
        let empty = cli.directory.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        var info = stat()
        XCTAssertEqual(lstat(empty.path, &info), 0)
        let expected = Int64(info.st_blocks) * 512
        let args = ["project", "size", "empty"]
        let full = try cli.run(args + ["--json"]).jsonObject()
        let short = try cli.run(args + ["--summary", "--json"]).jsonObject()
        let accounting = try XCTUnwrap(full["spaceAccounting"] as? [String: Any])
        XCTAssertEqual(accounting["stableFootprintBytes"] as? Int64, expected)
        XCTAssertEqual(accounting["measurementComplete"] as? Bool, true)
        XCTAssertEqual((full["summary"] as? [String: Any])?["projectCount"] as? Int, 0)
        for key in ["scope", "summary", "spaceAccounting"] {
            XCTAssertEqual(full[key] as? NSDictionary, short[key] as? NSDictionary)
        }
        XCTAssertEqual(full["coverage"] as? String, short["coverage"] as? String)
        XCTAssertEqual(full["gaps"] as? NSArray, short["gaps"] as? NSArray)
        XCTAssertEqual(try cli.run(args + ["--strict", "--json"]).status, 0)
        XCTAssertEqual(full["coverage"] as? String, "complete")
        XCTAssertEqual((full["gaps"] as? NSArray)?.count, 0)
        XCTAssertEqual(accounting["unresolvedBytes"] as? Int64, expected)
        if expected > 0 {
            XCTAssertFalse(try XCTUnwrap(accounting["confidenceReasons"] as? [String]).isEmpty)
        }
    }

    func testSameNamedProjectsReferenceOnlyTheirVerifiedRegularMarkers() throws {
        let cli = try fixture()
        for parent in ["blue", "red"] {
            try write("[package]\nname='tool'", "workspace/\(parent)/tool/Cargo.toml", in: cli)
            try write("[project]\nname='tool'", "workspace/\(parent)/tool/pyproject.toml", in: cli)
        }
        try write("{\"external-marker-secret\":true}", "outside/package.json", in: cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("workspace/blue/tool/package.json").path,
            withDestinationPath: "../../../outside/package.json")
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("workspace/red/tool/package.json"), withIntermediateDirectories: false)
        try write("{}", "workspace/green/tool/package.json", in: cli)
        let result = try cli.run(["project", "size", "workspace", "--json"])
        let document = try result.jsonObject()
        let projects = try XCTUnwrap(document["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 3)
        let evidence = try XCTUnwrap(document["evidence"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: try evidence.map { item in
            (try XCTUnwrap(item["id"] as? String), item)
        })
        for project in projects {
            let root = try XCTUnwrap(project["root"] as? String)
            let node = root.hasSuffix("/green/tool")
            XCTAssertEqual(project["ecosystems"] as? [String], node ? ["node"] : ["python", "rust"])
            let accepted = Set((node ? ["package.json"] : ["Cargo.toml", "pyproject.toml"]).map { root + "/" + $0 })
            let refs = try XCTUnwrap(project["evidenceRefs"] as? [String])
            var referencedSources = Set<String>()
            for ref in refs {
                let item = try XCTUnwrap(byID[ref])
                let source = try XCTUnwrap(item["source"] as? String)
                XCTAssertTrue(accepted.contains(source), "Unverified or another project's marker: " + source)
                referencedSources.insert(source)
                var info = stat()
                XCTAssertEqual(lstat(source, &info), 0)
                XCTAssertEqual(info.st_mode & S_IFMT, S_IFREG)
                if !node { XCTAssertFalse((item["value"] as? String ?? "").contains("package.json")) }
            }
            XCTAssertEqual(referencedSources, accepted)
        }
        let gaps = try XCTUnwrap(document["gaps"] as? [[String: Any]])
        for parent in ["blue", "red"] {
            XCTAssertTrue(gaps.contains { ($0["subject"] as? String)?.hasSuffix("/\(parent)/tool/package.json") == true && $0["code"] as? String == "marker_not_regular" })
        }
        XCTAssertFalse(result.stdout.contains("external-marker-secret"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

}
