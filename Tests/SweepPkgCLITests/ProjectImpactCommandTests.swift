import Foundation
import XCTest
import SweepPkgCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

final class ProjectImpactCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let directory = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return cli
    }
    private func write(_ value: String, _ path: String, _ cli: CLIFixture) throws {
        let url = cli.directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(value.utf8).write(to: url)
    }
    private func rows(_ doc: [String: Any], _ key: String) -> [[String: Any]] { doc[key] as? [[String: Any]] ?? [] }
    private func environment(_ prefix: String, _ cli: CLIFixture, consumerVersion: String = "1.0") throws -> String {
        try write("consumer==1.0\nmissing-lib==2.0\n", "\(prefix)/requirements.txt", cli)
        try write("version = 3.12.4", "\(prefix)/.venv/pyvenv.cfg", cli)
        try write("#!/bin/sh\ntouch must-not-execute", "\(prefix)/.venv/bin/python3", cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.directory.appendingPathComponent("\(prefix)/.venv/bin/python3").path)
        for (name, version, dependencies) in [("base-lib", "1.0", ""), ("middle", "1.0", "Requires-Dist: base-lib\n"), ("consumer", consumerVersion, "Requires-Dist: middle\n")] {
            let site = "\(prefix)/.venv/lib/python3.12/site-packages"
            let module = name.replacingOccurrences(of: "-", with: "_")
            try write("Name: \(name)\nVersion: \(version)\n\(dependencies)", "\(site)/\(module)-\(version).dist-info/METADATA", cli)
            try write("\(module)/__init__.py,,\n", "\(site)/\(module)-\(version).dist-info/RECORD", cli)
            try write("", "\(site)/\(module)/__init__.py", cli)
        }
        let pointer = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("\(prefix)/.venv/lib/python3.12/site-packages").path, nil))
        defer { free(pointer) }
        let path = String(cString: pointer)
        return PackageIdentity.make(providerID: "pip", name: "base-lib", version: "1.0", normalizedPath: PathNormalizer(homeDir: cli.directory.appendingPathComponent(".sweep-test-home").path).normalize(path), arch: HostInfo.current().arch).canonicalKey
    }
    func testImpactSeparatesInstancesFindsSharedProjectChainsAndProjectLocalRepair() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        _ = try environment("scope/gamma", cli)
        try write("consumer==1.0", "scope/beta/requirements.txt", cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("scope/beta/.venv").path, withDestinationPath: "../alpha/.venv")
        let args = ["project", "impact", "scope/alpha", "--root", "scope", "--instance", id]
        let full = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(full["kind"] as? String, "project_impact")
        XCTAssertEqual(full["coverage"] as? String, "partial", String(describing: full))
        let projects = rows(full, "affectedProjects")
        XCTAssertEqual(projects.count, 2)
        XCTAssertTrue(projects.allSatisfy { !String(describing: $0).contains("gamma") })
        XCTAssertTrue(projects.allSatisfy { ($0["dependencyPath"] as? [String])?.count == 3 })
        XCTAssertEqual(rows(full, "dependents").count, 2)
        XCTAssertTrue(rows(full, "requirements").contains { $0["status"] as? String == "missing" && $0["name"] as? String == "missing-lib" })
        XCTAssertTrue(rows(full, "previews").contains { $0["action"] as? String == "install" && ($0["arguments"] as? [String])?.contains("missing-lib==2.0") == true })
        XCTAssertTrue(rows(full, "previews").allSatisfy { $0["executableAction"] as? Bool == false })
        XCTAssertTrue(rows(full, "gaps").contains { $0["code"] as? String == "outside_scope_unknown" })
        let summary = try cli.run(args + ["--summary", "--json"]).jsonObject()
        XCTAssertEqual(summary["summary"] as? NSDictionary, full["summary"] as? NSDictionary)
        for key in ["affectedProjects", "dependents", "requirements", "previews", "evidence", "findings", "processes"] { XCTAssertNil(summary[key]) }
        XCTAssertNotNil(summary["nextQuery"])
        let strict = try cli.run(args + ["--strict", "--json"])
        XCTAssertEqual(strict.status, 1)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(strict.stdout.utf8)))
        let text = try cli.run(args)
        XCTAssertTrue(text.stdout.contains("partial") && text.stdout.contains("outside_scope_unknown"))
        let ids = Set(rows(full, "evidence").compactMap { $0["id"] as? String })
        for key in ["affectedProjects", "findings", "dependents"] {
            for row in rows(full, key) { XCTAssertTrue(Set(row["evidenceRefs"] as? [String] ?? []).isSubset(of: ids)) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.directory.appendingPathComponent("must-not-execute").path))
    }
    func testMissingInstanceInvalidPIDAndBoundedPrivateInputs() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        let args = ["project", "impact", "scope/alpha", "--instance", id]
        XCTAssertEqual(try cli.run(args + ["--pid", "0", "--json"]).status, 2)
        XCTAssertEqual(try cli.run(args + ["--pid", "-1", "--json"]).status, 2)
        XCTAssertEqual(try cli.run(["project", "impact", "absent", "--instance", id, "--json"]).status, 1)
        let unknown = try cli.run(["project", "impact", "scope/alpha", "--instance", "unknown-instance", "--json"])
        XCTAssertEqual(unknown.status, 1)
        let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(unknown.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(doc["coverage"] as? String, "unavailable")
        try write("{\"kind\":\"test-secret-token\"}", "snapshot.json", cli)
        let invalid = try cli.run(args + ["--snapshot", "snapshot.json", "--json"])
        XCTAssertEqual(invalid.status, 1)
        XCTAssertFalse((invalid.stdout + invalid.stderr).contains("test-secret-token"))
        let help = try cli.run(["project", "impact", "--help"])
        XCTAssertEqual(help.status, 0)
        for option in ["--instance", "--snapshot", "--manifest", "--pid", "--root", "--summary", "--strict"] { XCTAssertTrue(help.stdout.contains(option)) }
    }
    func testExplicitProcessUsesOwnedFileNotSiblingPackageOrSharedInterpreter() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        let file = cli.directory.appendingPathComponent("scope/alpha/.venv/lib/python3.12/site-packages/base_lib/__init__.py")
        let ready = cli.directory.appendingPathComponent("ready")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "exec 3<'" + file.path + "'; printf ready >'" + ready.path + "'; exec /bin/sleep 30"]
        process.currentDirectoryURL = cli.directory
        process.environment = ["PATH": cli.directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": cli.directory.appendingPathComponent(".sweep-test-home").path,
            "CFFIXED_USER_HOME": cli.directory.appendingPathComponent(".sweep-test-home").path, "TMPDIR": cli.directory.appendingPathComponent(".sweep-test-tmp").path,
            "SWEEP_PKG_STATE_DIR": cli.directory.appendingPathComponent("state").path, "SWEEP_PKG_REGISTRY_PATH": cli.directory.appendingPathComponent("registry.json").path]
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: ready.path) { break }
            Thread.sleep(forTimeInterval: 0.01)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path))
        let args = ["project", "impact", "scope/alpha", "--instance", id, "--pid", String(process.processIdentifier), "--json"]
        let report = try cli.run(args).jsonObject()
        XCTAssertEqual(rows(report, "processes").map { $0["pid"] as? Int }, [Int(process.processIdentifier)])
        XCTAssertTrue(rows(report, "previews").contains { $0["action"] as? String == "stop_service" && $0["status"] as? String == "blocked" })
        try write("", "scope/alpha/.npm/_npx/task/index.js", cli)
        let unrelated = Process()
        unrelated.executableURL = URL(fileURLWithPath: "/bin/sh")
        unrelated.arguments = ["-c", "exec 3<'" + cli.directory.appendingPathComponent("scope/alpha/.npm/_npx/task/index.js").path + "'; exec /bin/sleep 30"]
        unrelated.environment = process.environment
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate() }; unrelated.waitUntilExit() }
        Thread.sleep(forTimeInterval: 0.05)
        let unrelatedReport = try cli.run(["project", "impact", "scope/alpha", "--instance", id, "--pid", String(unrelated.processIdentifier), "--json"]).jsonObject()
        XCTAssertTrue(rows(unrelatedReport, "processes").isEmpty)
        let sibling = id.replacingOccurrences(of: "base-lib", with: "consumer")
        let other = try cli.run(["project", "impact", "scope/alpha", "--instance", sibling, "--pid", String(process.processIdentifier), "--json"]).jsonObject()
        XCTAssertTrue(rows(other, "processes").isEmpty)
        XCTAssertTrue(process.isRunning)
    }
    func testPython3OnlyAndLargeRecordedFileRemainVerifiedWithoutReadingPayload() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        let payload = cli.directory.appendingPathComponent("scope/alpha/.venv/lib/python3.12/site-packages/base_lib/__init__.py")
        let handle = try FileHandle(forWritingTo: payload)
        try handle.truncate(atOffset: 16_777_216)
        try handle.close()
        let report = try cli.run(["project", "impact", "scope/alpha", "--instance", id, "--json"]).jsonObject()
        XCTAssertFalse(rows(report, "gaps").contains { $0["code"] as? String == "package_files_unverified" })
        XCTAssertTrue(rows(report, "requirements").contains { $0["name"] as? String == "consumer" && $0["status"] as? String == "satisfied" })
        XCTAssertTrue(rows(report, "previews").contains { ($0["executable"] as? String)?.hasSuffix("/bin/python3") == true })
    }

    private func snapshot(_ cli: CLIFixture, transform: (inout [String: Any]) -> Void = { _ in }) throws {
        let rootURL = cli.directory.appendingPathComponent("scope/alpha/.venv")
        let ptr = try XCTUnwrap(realpath(rootURL.path, nil)); defer { free(ptr) }
        let root = String(cString: ptr)
        let home = cli.directory.appendingPathComponent(".sweep-test-home").path
        let envID = EnvironmentID.make(kind: .venv, normalizedRootPath: PathNormalizer(homeDir: home).normalize(root), arch: HostInfo.current().arch)
        let site = root + "/lib/python3.12/site-packages"
        let packages = ["base-lib", "middle", "consumer"].map { name in
            let identity = PackageIdentity.make(providerID: "pip", name: name, version: "1.0", normalizedPath: PathNormalizer(homeDir: home).normalize(site), arch: HostInfo.current().arch)
            return Package(name: name, version: "1.0", providerID: "pip", installPath: site, environmentId: envID, fingerprint: identity.instanceFingerprint, instanceId: identity.canonicalKey)
        }
        let dependencies = DependencyCollectionResult(byInstanceId: packages.reduce(into: [:]) { result, package in
            result[package.analysisKey] = .init(directDependencies: package.name == "consumer" ? ["middle"] : package.name == "middle" ? ["base-lib"] : [])
        })
        let environment = EnvironmentScanResult(id: envID, label: "fixture", kind: .venv, executablePath: root + "/bin/python3", rootPath: root, status: .ok, packages: packages)
        let scan = PackageScanResult(providerID: "pip", displayName: "pip", status: .ok, packages: packages, environments: [environment])
        let document = SnapshotDocument(generatedAt: "2026-01-01T00:00:00Z", scope: ["pip"], providers: [ProviderScanRecord(scan, dependencies: dependencies)])
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: SweepPkgJSON.encode(document)) as? [String: Any])
        transform(&object)
        try JSONSerialization.data(withJSONObject: object).write(to: cli.directory.appendingPathComponent("snapshot.json"))
    }
    func testSnapshotIdentityCoverageAndDuplicateKeysAreExplicitWithoutFalseMissing() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        try snapshot(cli)
        let args = ["project", "impact", "scope/alpha", "--instance", id, "--snapshot", "snapshot.json", "--json"]
        let valid = try cli.run(args).jsonObject()
        XCTAssertTrue(rows(valid, "evidence").contains { $0["observedAt"] as? String == "2026-01-01T00:00:00Z" })
        for field in ["environment", "fingerprint", "missing", "dependencies"] {
            try snapshot(cli) { object in
                var providers = object["providers"] as! [[String: Any]]
                var packages = providers[0]["packages"] as! [[String: Any]]
                if field == "environment" {
                    var envs = providers[0]["environments"] as! [[String: Any]]
                    envs[0]["id"] = "forged-environment"
                    providers[0]["environments"] = envs
                    for index in packages.indices { packages[index]["environmentId"] = "forged-environment" }
                } else if field == "fingerprint" { packages[0]["fingerprint"] = "forged" }
                else if field == "missing" { packages.removeAll { $0["name"] as? String == "consumer" } }
                else { for index in packages.indices { packages[index].removeValue(forKey: "dependencies") } }
                providers[0]["packages"] = packages
                object["providers"] = providers
            }
            let report = try cli.run(args).jsonObject()
            XCTAssertTrue(rows(report, "gaps").contains { ($0["code"] as? String)?.hasPrefix("snapshot_") == true }, field)
            XCTAssertFalse(rows(report, "requirements").contains { $0["name"] as? String == "consumer" && $0["status"] as? String == "missing" }, field)
            XCTAssertFalse(rows(report, "previews").contains { $0["arguments"] != nil }, field)
            if field == "environment" { XCTAssertNotEqual((report["instance"] as? [String: Any])?["environmentId"] as? String, "forged-environment") }
        }
        try write("{\"schemaVersion\":2,\"schemaVersion\":2}", "snapshot.json", cli)
        let duplicate = try cli.run(args)
        XCTAssertEqual(duplicate.status, 1)
        XCTAssertTrue(duplicate.stdout.contains("snapshot_invalid"))
        try write(String(repeating: "[", count: 600) + "0" + String(repeating: "]", count: 600), "snapshot.json", cli)
        XCTAssertEqual(try cli.run(args).status, 1)
    }
    func testLocalNodeRequirementsAndNoGlobalRepairOrUnrelatedProjectPlans() throws {
        let cli = try fixture()
        try write("{\"dependencies\":{\"consumer\":\"1.0\",\"missing\":\"2.0\"}}", "scope/node/package.json", cli)
        try write("{\"name\":\"consumer\",\"version\":\"1.0\",\"dependencies\":{\"base-lib\":\"1.0\"}}", "scope/node/node_modules/consumer/package.json", cli)
        try write("{\"name\":\"base-lib\",\"version\":\"1.0\"}", "scope/node/node_modules/base-lib/package.json", cli)
        let ptr = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("scope/node/node_modules/base-lib").path, nil)); defer { free(ptr) }
        let id = PackageIdentity.make(providerID: "npm", name: "base-lib", version: "1.0", normalizedPath: String(cString: ptr), arch: HostInfo.current().arch).canonicalKey
        let report = try cli.run(["project", "impact", "scope/node", "--instance", id, "--json"]).jsonObject()
        XCTAssertEqual(rows(report, "affectedProjects").count, 1)
        XCTAssertTrue(rows(report, "requirements").contains { $0["name"] as? String == "consumer" && $0["status"] as? String == "satisfied" })
        XCTAssertFalse(rows(report, "previews").contains { ($0["arguments"] as? [String])?.contains("-g") == true })
        let pipID = try environment("scope/alpha", cli)
        _ = try environment("scope/gamma", cli, consumerVersion: "2.0")
        let pip = try cli.run(["project", "impact", "scope/alpha", "--root", "scope", "--instance", pipID, "--json"]).jsonObject()
        XCTAssertFalse(rows(pip, "previews").contains { String(describing: $0["parameters"]).contains("gamma") })
    }

    func testManifestMergesEvidenceAndTextRetainsCompletePreviewAndCounts() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        _ = try environment("scope/gamma", cli)
        try write("consumer==1.0", "scope/beta/requirements.txt", cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("scope/beta/.venv").path, withDestinationPath: "../alpha/.venv")
        try snapshot(cli)
        let ptr = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("scope/alpha/.venv").path, nil)); defer { free(ptr) }
        let root = String(cString: ptr)
        let host = try JSONSerialization.jsonObject(with: SweepPkgJSON.encode(HostInfo.current()))
        let manifest: [String: Any] = ["schemaVersion": 2, "kind": "manifest", "generatedAt": "2026-01-01T00:00:00Z", "tool": ["name": "sweep-pkg", "version": "fixture"], "host": host, "selectionMode": "explicit", "environments": [], "warnings": [], "packages": [["provider": "pip", "name": "consumer", "version": "1.0", "environmentPath": root], ["provider": "pip", "name": "missing-lib", "version": "2.0", "environmentPath": root], ["provider": "pip", "name": "unknown-lib", "version": "1.0"], ["provider": "pip", "name": "external-lib", "version": "1.0", "environmentPath": cli.directory.appendingPathComponent("external").path]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: cli.directory.appendingPathComponent("manifest.json"))
        let args = ["project", "impact", "scope/alpha", "--root", "scope", "--instance", id, "--snapshot", "snapshot.json", "--manifest", "manifest.json"]
        let report = try cli.run(args + ["--json"]).jsonObject()
        XCTAssertEqual(rows(report, "affectedProjects").count, 2)
        let consumer = rows(report, "requirements").filter { $0["name"] as? String == "consumer" }
        XCTAssertEqual(consumer.count, 2)
        XCTAssertEqual((consumer.first?["evidenceRefs"] as? [String])?.count, 2)
        XCTAssertTrue(rows(report, "evidence").contains { ($0["source"] as? String)?.hasSuffix("manifest.json") == true })
        let installs = rows(report, "previews").filter { $0["object"] as? String == "missing-lib" }
        XCTAssertEqual(installs.count, 1)
        XCTAssertEqual((installs.first?["impacts"] as? [String])?.count, 2)
        for gap in rows(report, "gaps") where gap["code"] as? String == "manifest_target_unknown" {
            XCTAssertFalse((gap["evidenceRefs"] as? [String] ?? []).isEmpty)
        }
        for dependent in rows(report, "dependents") {
            let refs = dependent["evidenceRefs"] as? [String] ?? []
            XCTAssertEqual(refs.count, Set(refs).count)
        }
        XCTAssertEqual((report["summary"] as? [String: Any])?["targetUnknownCount"] as? Int, 2)
        XCTAssertTrue(rows(report, "requirements").contains { $0["name"] as? String == "unknown-lib" && $0["status"] as? String == "target_unknown" })
        let scope = try XCTUnwrap(report["scope"] as? [String: Any])
        XCTAssertEqual(scope["processVisibility"] as? String, "not_requested")
        XCTAssertEqual(scope["instanceId"] as? String, id)
        XCTAssertTrue((scope["snapshot"] as? String)?.hasSuffix("snapshot.json") == true)
        XCTAssertTrue((scope["manifest"] as? String)?.hasSuffix("manifest.json") == true)
        let text = try cli.run(args)
        for value in ["host", "Parameters", "Arguments", "Direct", "Transitive", "missing", "version mismatch", "target unknown", "uncovered"] { XCTAssertTrue(text.stdout.contains(value), value) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cli.directory.appendingPathComponent("scope/alpha/.venv/bin/python3").path)
        let nonexecutable = try cli.run(["project", "impact", "scope/alpha", "--instance", id, "--json"]).jsonObject()
        XCTAssertFalse(rows(nonexecutable, "previews").contains { $0["arguments"] != nil })
        XCTAssertTrue(rows(nonexecutable, "gaps").contains { $0["code"] as? String == "environment_executable_unverified" })
    }

    func testPortableManifestAndLegacyAbsoluteIdentityPreserveSupportedRequirements() throws {
        let cli = try fixture()
        let home = cli.directory.appendingPathComponent(".sweep-test-home").path
        let relativeProject = ".sweep-test-home/workspace/alpha"
        _ = try environment(relativeProject, cli)
        let pointer = try XCTUnwrap(realpath(cli.directory.appendingPathComponent(relativeProject + "/.venv/lib/python3.12/site-packages").path, nil)); defer { free(pointer) }
        let site = String(cString: pointer)
        let envRoot = URL(fileURLWithPath: site).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        let id = PackageIdentity.make(providerID: "pip", name: "base-lib", version: "1.0", normalizedPath: site, arch: HostInfo.current().arch).canonicalKey
        let envID = EnvironmentID.make(kind: .venv, normalizedRootPath: envRoot, arch: HostInfo.current().arch)
        let packages = ["base-lib", "middle", "consumer"].map { name in
            let identity = PackageIdentity.make(providerID: "pip", name: name, version: "1.0", normalizedPath: site, arch: HostInfo.current().arch)
            return Package(name: name, version: "1.0", providerID: "pip", installPath: site, environmentId: envID, fingerprint: identity.instanceFingerprint, instanceId: identity.canonicalKey)
        }
        let dependencies = DependencyCollectionResult(byInstanceId: packages.reduce(into: [:]) { result, package in
            result[package.analysisKey] = .init(directDependencies: package.name == "consumer" ? ["middle"] : package.name == "middle" ? ["base-lib"] : [])
        })
        let env = EnvironmentScanResult(id: envID, label: "fixture", kind: .venv, executablePath: envRoot + "/bin/python3", rootPath: envRoot, status: .ok, packages: packages)
        let scan = PackageScanResult(providerID: "pip", displayName: "pip", status: .ok, packages: packages, environments: [env])
        try SweepPkgJSON.encode(SnapshotDocument(scope: ["pip"], providers: [ProviderScanRecord(scan, dependencies: dependencies)])).write(to: cli.directory.appendingPathComponent("snapshot.json"))
        let host = try JSONSerialization.jsonObject(with: SweepPkgJSON.encode(HostInfo.current()))
        let manifest: [String: Any] = ["schemaVersion": 2, "kind": "manifest", "generatedAt": "2026-01-01T00:00:00Z", "tool": ["name": "sweep-pkg", "version": "fixture"], "host": host, "selectionMode": "explicit", "environments": [], "warnings": [], "packages": [["provider": "pip", "name": "consumer", "version": "2.0", "environmentPath": "~/workspace/alpha/.venv"], ["provider": "pip", "name": "missing-lib", "version": "2.0", "environmentPath": "~/workspace/alpha/.venv/bin/python3"], ["provider": "cargo", "name": "cargo-tool", "version": "1.0"], ["provider": "pip", "name": "external-lib", "version": "1.0", "environmentPath": "~/outside/.venv"]]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: cli.directory.appendingPathComponent("manifest.json"))
        let result = try cli.run(["project", "impact", relativeProject, "--root", home, "--instance", id, "--snapshot", "snapshot.json", "--manifest", "manifest.json", "--json"]).jsonObject()
        XCTAssertEqual((result["instance"] as? [String: Any])?["instanceId"] as? String, id)
        XCTAssertTrue(rows(result, "requirements").contains { $0["name"] as? String == "consumer" && $0["status"] as? String == "version_mismatch" })
        XCTAssertTrue(rows(result, "requirements").contains { $0["name"] as? String == "missing-lib" && $0["status"] as? String == "missing" })
        XCTAssertTrue(rows(result, "requirements").contains { $0["provider"] as? String == "cargo" && $0["status"] as? String == "uncovered" })
        XCTAssertTrue(rows(result, "requirements").contains { $0["name"] as? String == "external-lib" && $0["status"] as? String == "target_unknown" })
        XCTAssertFalse(rows(result, "gaps").contains { $0["code"] as? String == "manifest_invalid" })
        let homePointer = try XCTUnwrap(realpath(home, nil)); defer { free(homePointer) }
        let canonicalHome = String(cString: homePointer)
        let plainArgs = ["project", "impact", relativeProject, "--root", canonicalHome, "--instance", id, "--json"]
        let plain = try cli.run(plainArgs, environment: ["HOME": canonicalHome]).jsonObject()
        XCTAssertEqual((plain["instance"] as? [String: Any])?["instanceId"] as? String, id)
        let homeID = PackageIdentity.make(providerID: "pip", name: "base-lib", version: "1.0", normalizedPath: PathNormalizer(homeDir: canonicalHome).normalize(site), arch: HostInfo.current().arch).canonicalKey
        let homeNormalized = try cli.run(["project", "impact", relativeProject, "--root", canonicalHome, "--instance", homeID, "--json"], environment: ["HOME": canonicalHome]).jsonObject()
        XCTAssertEqual((homeNormalized["instance"] as? [String: Any])?["instanceId"] as? String, homeID)
    }

    func testLibraryAliasIsDeduplicatedAndMalformedNodeMetadataIsNotTrusted() throws {
        let cli = try fixture()
        let id = try environment("scope/alpha", cli)
        try FileManager.default.createSymbolicLink(atPath: cli.directory.appendingPathComponent("scope/alpha/.venv/lib64").path, withDestinationPath: "lib")
        let pip = try cli.run(["project", "impact", "scope/alpha", "--instance", id, "--json"]).jsonObject()
        XCTAssertEqual(rows(pip, "dependents").count, 2)
        XCTAssertFalse(rows(pip, "gaps").contains { $0["code"] as? String == "environment_scan_failed" })
        try write("{\"dependencies\":{\"consumer\":\"1.0\"}}", "scope/node/package.json", cli)
        try write("{\"name\":\"base-lib\",\"version\":\"1.0\"}", "scope/node/node_modules/base-lib/package.json", cli)
        let ptr = try XCTUnwrap(realpath(cli.directory.appendingPathComponent("scope/node/node_modules/base-lib").path, nil)); defer { free(ptr) }
        let nodeID = PackageIdentity.make(providerID: "npm", name: "base-lib", version: "1.0", normalizedPath: String(cString: ptr), arch: HostInfo.current().arch).canonicalKey
        for metadata in ["{\"name\":\"consumer\",\"version\":\"1.0\",\"dependencies\":\"invalid\"}", "{\"name\":\"other\",\"name\":\"consumer\",\"version\":\"1.0\",\"dependencies\":{\"base-lib\":\"1.0\"}}"] {
            try write(metadata, "scope/node/node_modules/consumer/package.json", cli)
            let node = try cli.run(["project", "impact", "scope/node", "--instance", nodeID, "--json"]).jsonObject()
            XCTAssertTrue(rows(node, "gaps").contains { $0["code"] as? String == "package_metadata_invalid" })
            XCTAssertTrue(rows(node, "affectedProjects").isEmpty)
        }
    }

}
