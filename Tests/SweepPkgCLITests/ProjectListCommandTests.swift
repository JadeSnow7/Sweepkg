import Foundation
import XCTest
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectListCommandTests: XCTestCase {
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

    private func resolved(_ url: URL) throws -> String {
        let pointer = try XCTUnwrap(realpath(url.path, nil))
        defer { free(pointer) }
        return String(cString: pointer)
    }

    private func git(_ args: [String], in directory: URL, cli: CLIFixture) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + args
        process.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
                               "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path,
                               "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path,
                               "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path,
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

    func testListsNestedProjectsAndSkipsDependenciesAndLinks() throws {
        let cli = try fixture()
        try write("{\"workspaces\":[\"apps/*\"]}", "workspace/package.json", in: cli)
        try write("[project]\nname='api'", "workspace/apps/api/pyproject.toml", in: cli)
        try write("[package]\nname='api'", "workspace/other/api/Cargo.toml", in: cli)
        for name in ["node_modules", ".venv", ".build", "target", ".git"] {
            try write("{}", "workspace/\(name)/nested/package.json", in: cli)
        }
        try write("ref: refs/heads/main\n", "workspace/.git/HEAD", in: cli)
        try write("{\"token\":\"list-outside-secret\"}", "outside/package.json", in: cli)
        let workspace = cli.directory.appendingPathComponent("workspace")
        try FileManager.default.createSymbolicLink(atPath: workspace.appendingPathComponent("loop").path, withDestinationPath: ".")
        try FileManager.default.createSymbolicLink(atPath: workspace.appendingPathComponent("external").path, withDestinationPath: "../outside")
        let result = try cli.run(["project", "list", "--root", "workspace", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["kind"] as? String, "project_list")
        XCTAssertEqual(doc["coverage"] as? String, "complete")
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 3)
        XCTAssertEqual(projects.compactMap { ($0["root"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }, ["workspace", "api", "api"])
        XCTAssertFalse(result.stdout.contains("list-outside-secret"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testRealWorktreesShareOnlyVerifiedRepositoryAndKeepIndependentRoots() throws {
        let cli = try fixture()
        try write("{\"workspaces\":[\"apps/*\"]}", "workspace/main/package.json", in: cli)
        let root = cli.directory.appendingPathComponent("workspace")
        let main = root.appendingPathComponent("main")
        try git(["init", "-b", "main"], in: main, cli: cli)
        try git(["add", "package.json"], in: main, cli: cli)
        try git(["commit", "-m", "initial"], in: main, cli: cli)
        let linked = URL(fileURLWithPath: try resolved(root)).appendingPathComponent("linked")
        try git(["worktree", "add", "-b", "linked", linked.path], in: main, cli: cli)
        try write("[project]\nname='api'", "workspace/main/apps/api/pyproject.toml", in: cli)
        try write("[project]\nname='api'", "workspace/linked/apps/api/pyproject.toml", in: cli)
        let result = try cli.run(["project", "list", "--root", root.path, "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "complete")
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 4)
        let mainPath = try resolved(main)
        let linkedPath = try resolved(linked)
        let text = try cli.run(["project", "list", "--root", root.path])
        XCTAssertEqual(text.status, 0, text.stderr)
        XCTAssertTrue(text.stdout.contains("Repository " + mainPath))
        XCTAssertTrue(text.stdout.contains("Worktree " + mainPath))
        XCTAssertTrue(text.stdout.contains("Worktree " + linkedPath))
        XCTAssertTrue(text.stdout.contains("Workspace " + mainPath))
        XCTAssertTrue(text.stdout.contains("Workspace " + linkedPath))
        let summaryText = try cli.run(["project", "list", "--root", root.path, "--summary"])
        XCTAssertEqual(summaryText.status, 0)
        for detail in ["Repository ", "Worktree ", "Workspace ", "Evidence "] { XCTAssertFalse(summaryText.stdout.contains(detail)) }
        XCTAssertEqual(Set(projects.compactMap { $0["repositoryRoot"] as? String }), [mainPath])
        XCTAssertEqual(Set(projects.compactMap { $0["worktreeRoot"] as? String }), [mainPath, linkedPath])
        for item in projects where (item["root"] as? String)?.hasSuffix("/apps/api") == true {
            XCTAssertEqual(item["workspaceRoot"] as? String, item["worktreeRoot"] as? String)
        }
        let evidence = try XCTUnwrap(doc["evidence"] as? [[String: Any]])
        let ids = evidence.compactMap { $0["id"] as? String }
        XCTAssertEqual(Set(ids).count, ids.count)
        for item in projects {
            for reference in item["evidenceRefs"] as? [String] ?? [] { XCTAssertTrue(ids.contains(reference)) }
        }
        let inspected = try cli.run(["project", "inspect", linked.appendingPathComponent("apps/api").path, "--root", root.path, "--json"]).jsonObject()
        let item = try XCTUnwrap((inspected["projects"] as? [[String: Any]])?.first)
        XCTAssertEqual(item["repositoryRoot"] as? String, mainPath)
        XCTAssertEqual(item["worktreeRoot"] as? String, linkedPath)
        XCTAssertEqual(item["workspaceRoot"] as? String, linkedPath)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testGitPointersOutsideScopeAndFalseBacklinksDoNotLeakOrGroup() throws {
        let cli = try fixture()
        let secret = "outside-git-secret"
        try write("{}", "workspace/project/package.json", in: cli)
        try write("gitdir: ../../\(secret)/.git/worktrees/linked\n", "workspace/project/.git", in: cli)
        try write("ref: refs/heads/main\n", "\(secret)/.git/HEAD", in: cli)
        let external = try cli.run(["project", "list", "--root", "workspace", "--json"])
        let doc = try external.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        let project = try XCTUnwrap((doc["projects"] as? [[String: Any]])?.first)
        XCTAssertNil(project["repositoryRoot"])
        XCTAssertFalse(external.stdout.contains(secret) || external.stderr.contains(secret))
        XCTAssertTrue((doc["gaps"] as? [[String: Any]] ?? []).contains { $0["code"] as? String == "git_metadata_out_of_scope" })

        try write("ref: refs/heads/main\n", "workspace/main/.git/HEAD", in: cli)
        try write("gitdir: ../main/.git/worktrees/project\n", "workspace/project/.git", in: cli)
        try write("../..\n", "workspace/main/.git/worktrees/project/commondir", in: cli)
        try write("../../../../unrelated/.git\n", "workspace/main/.git/worktrees/project/gitdir", in: cli)
        let mismatch = try cli.run(["project", "list", "--root", "workspace", "--json"]).jsonObject()
        XCTAssertNil((mismatch["projects"] as? [[String: Any]])?.first?["repositoryRoot"])
        XCTAssertTrue((mismatch["gaps"] as? [[String: Any]] ?? []).contains { $0["code"] as? String == "git_metadata_mismatch" })
    }

    func testGitMetadataDirectoryLinksAreNotFollowed() throws {
        let cli = try fixture()
        try write("{}", "workspace/project/package.json", in: cli)
        try write("gitdir: ../main/.git/worktrees/project\n", "workspace/project/.git", in: cli)
        try write("ref: refs/heads/main\n", "workspace/main/.git/HEAD", in: cli)
        try write("../../workspace/project/.git", "outside-sensitive-metadata/gitdir", in: cli)
        let admin = cli.directory.appendingPathComponent("workspace/main/.git/worktrees")
        try FileManager.default.createDirectory(at: admin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: admin.appendingPathComponent("project").path, withDestinationPath: "../../../../outside-sensitive-metadata")
        let result = try cli.run(["project", "list", "--root", "workspace", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertNil((doc["projects"] as? [[String: Any]])?.first?["repositoryRoot"])
        XCTAssertFalse(result.stdout.contains("outside-sensitive-metadata"))
    }

    #if os(macOS)
    func testWorktreePointersSupportTemporaryDirectoryAliases() throws {
        let cli = try fixture()
        for parent in [URL(fileURLWithPath: "/private/tmp"), cli.directory] {
            let root = parent.appendingPathComponent("sweep-worktree-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("main"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let main = root.appendingPathComponent("main")
            try Data("{}".utf8).write(to: main.appendingPathComponent("package.json"))
            try git(["init", "-b", "main"], in: main, cli: cli)
            try git(["add", "package.json"], in: main, cli: cli)
            try git(["commit", "-m", "initial"], in: main, cli: cli)
            let linked = root.appendingPathComponent("linked")
            try git(["worktree", "add", "-b", "linked", linked.path], in: main, cli: cli)
            let originalMarker = linked.appendingPathComponent(".git")
            let originalText = try String(contentsOf: originalMarker, encoding: .utf8)
            let aliasText = originalText.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
                .replacingOccurrences(of: "/private/var/", with: "/var/")
            try aliasText.write(to: originalMarker, atomically: false, encoding: .utf8)
            let backlink = main.appendingPathComponent(".git/worktrees/linked/gitdir")
            let originalBacklink = try String(contentsOf: backlink, encoding: .utf8)
            try originalBacklink.replacingOccurrences(of: "/private/tmp/", with: "/tmp/")
                .replacingOccurrences(of: "/private/var/", with: "/var/")
                .write(to: backlink, atomically: false, encoding: .utf8)
            let result = try cli.run(["project", "list", "--root", root.path, "--json"])
            let doc = try result.jsonObject()
            XCTAssertEqual(doc["coverage"] as? String, "complete", result.stdout)
            let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
            XCTAssertEqual(projects.count, 2)
            XCTAssertEqual(Set(projects.compactMap { $0["repositoryRoot"] as? String }), [try resolved(main)])
        }
    }
    #endif

    func testDirectoryChangesDuringDiscoveryRemainPartial() throws {
        let cli = try fixture()
        for index in 0..<1000 { try write("{}", "workspace/p\(index)/package.json", in: cli) }
        try cli.script("change-directories", """
            index=0
            : > "$1/.writer-ready"
            while [ "$index" -lt 100000 ]; do
                : > "$1/changing-$index"
                /bin/rm "$1/changing-$index"
                index=$((index + 1))
            done
            """)
        let writer = Process()
        writer.executableURL = cli.directory.appendingPathComponent("change-directories")
        writer.arguments = [cli.directory.appendingPathComponent("workspace").path]
        writer.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
                              "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path,
                              "SWEEP_TEST_CALLS": cli.calls.path,
                              "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path,
                              "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path]
        writer.standardOutput = FileHandle.nullDevice
        writer.standardError = FileHandle.nullDevice
        try writer.run()
        defer {
            if writer.isRunning { writer.terminate() }
            writer.waitUntilExit()
        }
        let ready = cli.directory.appendingPathComponent("workspace/.writer-ready")
        for _ in 0..<1000 where !FileManager.default.fileExists(atPath: ready.path) { usleep(1000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path))
        XCTAssertTrue(writer.isRunning)
        let doc = try cli.run(["project", "list", "--root", "workspace", "--json"]).jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertEqual((doc["projects"] as? [[String: Any]])?.count, 1000)
        XCTAssertTrue((doc["gaps"] as? [[String: Any]] ?? []).contains { $0["code"] as? String == "scan_changed" })
    }

    func testNestedRepositoriesDoNotInheritOuterWorkspaceOrInvalidMetadata() throws {
        let cli = try fixture()
        try write("{\"workspaces\":[\"apps/*\"]}", "workspace/package.json", in: cli)
        try write("ref: refs/heads/main\n", "workspace/.git/HEAD", in: cli)
        try write("{}", "workspace/apps/inner/package.json", in: cli)
        try write("ref: refs/heads/inner\n", "workspace/apps/inner/.git/HEAD", in: cli)
        try write("{}", "workspace/apps/broken/package.json", in: cli)
        try write("not-git", "workspace/apps/broken/.git", in: cli)
        let doc = try cli.run(["project", "list", "--root", "workspace", "--json"]).jsonObject()
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        let inner = try XCTUnwrap(projects.first { ($0["root"] as? String)?.hasSuffix("/inner") == true })
        XCTAssertNil(inner["workspaceRoot"])
        XCTAssertEqual(inner["worktreeRoot"] as? String, inner["root"] as? String)
        let broken = try XCTUnwrap(projects.first { ($0["root"] as? String)?.hasSuffix("/broken") == true })
        XCTAssertNil(broken["workspaceRoot"])
        XCTAssertNil(broken["repositoryRoot"])
        for path in ["workspace/apps/inner", "workspace/apps/broken"] {
            let inspected = try cli.run(["project", "inspect", path, "--root", "workspace", "--json"]).jsonObject()
            XCTAssertNil((inspected["projects"] as? [[String: Any]])?.first?["workspaceRoot"])
            if path.hasSuffix("broken") { XCTAssertNil((inspected["projects"] as? [[String: Any]])?.first?["repositoryRoot"]) }
        }
    }

    func testPartialResultsRetainUnreadableAndDamagedManifestGaps() throws {
        let cli = try fixture()
        try write("{}", "workspace/good/package.json", in: cli)
        try write("broken-json-sensitive", "workspace/bad-json/package.json", in: cli)
        try write("[project\nname='broken'", "workspace/bad-toml/pyproject.toml", in: cli)
        try write("{}", "workspace/unreadable/package.json", in: cli)
        let unreadable = cli.directory.appendingPathComponent("workspace/unreadable")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unreadable.path) }
        let result = try cli.run(["project", "list", "--root", "workspace", "--json"])
        let doc = try result.jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "partial")
        XCTAssertEqual((doc["projects"] as? [[String: Any]])?.count, 3)
        let gaps = try XCTUnwrap(doc["gaps"] as? [[String: Any]])
        XCTAssertEqual(gaps.filter { $0["code"] as? String == "manifest_parse_failed" }.count, 2)
        XCTAssertTrue(gaps.contains { $0["code"] as? String == "directory_access_denied" })
        XCTAssertFalse(result.stdout.contains("broken-json-sensitive"))
        let strict = try cli.run(["project", "list", "--root", "workspace", "--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertEqual(strict.stderr, "")
        XCTAssertEqual((try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)) as? [String: Any])?["coverage"] as? String, "partial")
    }

    func testComplexTomlIsOnlyReadAsDataAndDoesNotCreateFalseParseFailures() throws {
        let cli = try fixture()
        let manifest = #"""
            [project]
            name = "demo"
            dependencies = [
              "one[extra]>=1", # a comment containing [ and "
              'two',
            ]
            description = """A multiline
            description with ] and # characters."""
            [tool.demo]
            "quoted.key" = { path = "a\\b", enabled = true }
            """#
        try write(manifest, "workspace/pyproject.toml", in: cli)
        let doc = try cli.run(["project", "list", "--root", "workspace", "--json"]).jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "complete")
        XCTAssertEqual((doc["projects"] as? [[String: Any]])?.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testStableSummaryEmptyAndErrorExits() throws {
        let cli = try fixture()
        try write("{}", "workspace/z/package.json", in: cli)
        try write("[project]\nname='a'", "workspace/a/pyproject.toml", in: cli)
        let args = ["project", "list", "--root", "workspace"]
        let first = try cli.run(args + ["--json"]).jsonObject()
        var second = try cli.run(args + ["--json"]).jsonObject()
        var normalized = first
        normalized.removeValue(forKey: "generatedAt")
        second.removeValue(forKey: "generatedAt")
        XCTAssertEqual(normalized as NSDictionary, second as NSDictionary)
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        XCTAssertEqual(summary["summary"] as? NSDictionary, first["summary"] as? NSDictionary)
        XCTAssertEqual(summary["scope"] as? NSDictionary, first["scope"] as? NSDictionary)
        for key in ["projects", "evidence", "findings"] { XCTAssertNil(summary[key]) }
        XCTAssertEqual(summary["nextQuery"] as? [String], first["nextQuery"] as? [String])
        let text = try cli.run(args)
        XCTAssertEqual(text.status, 0)
        XCTAssertTrue(text.stdout.contains("2 projects") && text.stdout.contains("complete"))
        XCTAssertEqual(try cli.run(["project", "list"]).status, 2)
        XCTAssertEqual(try cli.run(["project", "list", "--root", ""]).status, 2)
        XCTAssertEqual(try cli.run(["project", "list", "--root", "missing", "--json"]).status, 1)
        try FileManager.default.createDirectory(at: cli.directory.appendingPathComponent("empty"), withIntermediateDirectories: false)
        let empty = try cli.run(["project", "list", "--root", "empty", "--json"]).jsonObject()
        XCTAssertEqual(empty["coverage"] as? String, "complete")
        XCTAssertEqual((empty["projects"] as? [[String: Any]])?.count, 0)
    }

    func testWideWorkspaceKeepsEveryProjectAndStableEvidenceWithinRoot() throws {
        let cli = try fixture()
        for index in 0..<500 { try write("{}", "workspace/project-\(index)/package.json", in: cli) }
        try write("{\"secret\":\"wide-outside-secret\"}", "outside/package.json", in: cli)
        let args = ["project", "list", "--root", "workspace", "--json"]
        let first = try cli.run(args)
        let firstDoc = try first.jsonObject()
        let secondDoc = try cli.run(args).jsonObject()
        XCTAssertEqual(firstDoc["coverage"] as? String, "complete")
        let projects = try XCTUnwrap(firstDoc["projects"] as? [[String: Any]])
        let evidence = try XCTUnwrap(firstDoc["evidence"] as? [[String: Any]])
        XCTAssertEqual(projects.count, 500)
        XCTAssertEqual(evidence.count, 500)
        XCTAssertEqual(projects as NSArray, secondDoc["projects"] as? NSArray)
        XCTAssertEqual(evidence as NSArray, secondDoc["evidence"] as? NSArray)
        let root = try resolved(cli.directory.appendingPathComponent("workspace"))
        let identifiers = Set(evidence.compactMap { $0["id"] as? String })
        XCTAssertEqual(identifiers.count, 500)
        for project in projects {
            XCTAssertTrue((project["root"] as? String)?.hasPrefix(root + "/") == true)
            for reference in project["evidenceRefs"] as? [String] ?? [] { XCTAssertTrue(identifiers.contains(reference)) }
        }
        XCTAssertFalse(first.stdout.contains("wide-outside-secret"))
        let inspected = try cli.run(["project", "inspect", "workspace/project-234", "--root", "workspace", "--json"]).jsonObject()
        XCTAssertEqual((inspected["projects"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((inspected["projects"] as? [[String: Any]])?.first?["root"] as? String, root + "/project-234")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testMarkerCaseAliasesMatchInspectionOnTheActualFilesystem() throws {
        let cli = try fixture()
        try write("{}", "workspace with spaces/variant/Package.JSON", in: cli)
        let canonical = cli.directory.appendingPathComponent("workspace with spaces/variant/package.json")
        let caseAliasExists = FileManager.default.fileExists(atPath: canonical.path)
        let inspected = try cli.run(["project", "inspect", "workspace with spaces/variant", "--json"]).jsonObject()
        let listed = try cli.run(["project", "list", "--root", "workspace with spaces", "--json"]).jsonObject()
        XCTAssertEqual(inspected["coverage"] as? String, "complete")
        XCTAssertEqual(listed["coverage"] as? String, "complete")
        XCTAssertEqual(inspected["projectState"] as? String, caseAliasExists ? "recognized" : "unrecognized")
        XCTAssertEqual((listed["projects"] as? [[String: Any]])?.count, caseAliasExists ? 1 : 0)
        if caseAliasExists {
            let project = try XCTUnwrap((listed["projects"] as? [[String: Any]])?.first)
            XCTAssertEqual(project["ecosystems"] as? [String], ["node"])
            XCTAssertEqual(project["root"] as? String, try resolved(canonical.deletingLastPathComponent()))
        }
    }

    func testExcludedDirectoryAliasesUseFilesystemIdentity() throws {
        let cli = try fixture()
        try write("{}", "workspace/NODE_MODULES/dependency/package.json", in: cli)
        try write("{}", "workspace/.GIT/internal/package.json", in: cli)
        try write("ref: refs/heads/main\n", "workspace/.GIT/HEAD", in: cli)
        let root = cli.directory.appendingPathComponent("workspace")
        let dependencyAliases = FileManager.default.fileExists(atPath: root.appendingPathComponent("node_modules").path)
        let gitAliases = FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
        if !dependencyAliases { try write("{}", "workspace/node_modules/skipped/package.json", in: cli) }
        if !gitAliases { try write("ref: refs/heads/main\n", "workspace/.git/HEAD", in: cli) }
        let doc = try cli.run(["project", "list", "--root", "workspace", "--json"]).jsonObject()
        XCTAssertEqual(doc["coverage"] as? String, "complete")
        let projects = try XCTUnwrap(doc["projects"] as? [[String: Any]])
        XCTAssertEqual(projects.count, (dependencyAliases ? 0 : 1) + (gitAliases ? 0 : 1))
        if !dependencyAliases {
            XCTAssertTrue(projects.contains { ($0["root"] as? String)?.hasSuffix("/NODE_MODULES/dependency") == true })
        }
    }

    func testListTextIncludesFindingsAndInspectionExplainsUnrecognizedNextStep() throws {
        let cli = try fixture()
        let project = cli.directory.appendingPathComponent("workspace/unknown project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: project.appendingPathComponent("Package.swift").path, withDestinationPath: "absent")
        let text = try cli.run(["project", "list", "--root", "workspace"])
        XCTAssertEqual(text.status, 0, text.stderr)
        XCTAssertTrue(text.stdout.contains("project_unrecognized"))
        XCTAssertTrue(text.stdout.contains(try resolved(project)))
        let summary = try cli.run(["project", "list", "--root", "workspace", "--summary"])
        XCTAssertEqual(summary.status, 0)
        XCTAssertFalse(summary.stdout.contains("project_unrecognized"))
        let inspect = try cli.run(["project", "inspect", "workspace/unknown project"])
        XCTAssertEqual(inspect.status, 0, inspect.stderr)
        XCTAssertTrue(inspect.stdout.contains("project directory"))
        XCTAssertTrue(inspect.stdout.contains("--root <workspace-directory>"))
    }
}
