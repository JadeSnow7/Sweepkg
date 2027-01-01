import Foundation
@testable import SweepPkgCore
import Testing

struct TargetSnapshotTests {
    func identity(_ id: String = String(repeating: "a", count: 64), verified: Bool = true, user: String? = "1000", session: String? = "session-1", state: String = "running", dependenciesComplete: Bool? = nil) -> TargetIdentity {
        .init(kind: "docker", id: "docker:" + SHA256Hasher.hexPrefix("unix:///tmp/docker.sock|" + id, byteCount: 16), name: "sample", platform: "linux/arm64", verified: verified, user: user, state: state, restartToken: session, endpoint: "unix:///tmp/docker.sock", interpreterVersion: "3.12", nativeID: id, dependenciesComplete: dependenciesComplete)
    }
    func snapshot(path: String = "/repo/.venv", version: String = "1", target: TargetIdentity? = nil, failed: Bool = false) -> SnapshotDocument {
        let pkg = Package(name: "Some_Pkg", version: version, providerID: "pip", installPath: path, environmentId: path)
        let env = EnvironmentScanResult(id: path, label: "test", kind: .venv, executablePath: path + "/bin/python", rootPath: path, status: failed ? .failed("denied") : .ok, packages: [pkg])
        let provider = PackageScanResult(providerID: "pip", displayName: "pip", status: failed ? .failed("denied") : .ok, packages: [pkg], environments: [env])
        return SnapshotDocument(scope: ["pip"], providers: [.init(provider)], target: target)
    }
    @Test func targetRoundTripAndLegacyIsolation() throws {
        let value = snapshot(target: identity())
        let data = try SweepPkgJSON.encode(value)
        #expect(try JSONDecoder().decode(SnapshotDocument.self, from: data) == value)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for kind in ["snapshot", "unknown"] {
            object["kind"] = kind
            #expect(throws: (any Error).self) { try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: object)) }
        }
        object["kind"] = "target_snapshot"
        object["target"] = NSNull()
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: object)) }
        object["kind"] = "snapshot"
        #expect(throws: (any Error).self) { try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: object)) }
    }
    @Test func invalidCoverageAndIdentityAreRejectedAtReadBoundary() throws {
        let data = try SweepPkgJSON.encode(snapshot(target: identity()))
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var mutations: [[String: Any]] = []
        var empty = original; empty["scope"] = []; mutations.append(empty)
        var duplicate = original; duplicate["scope"] = ["pip", "pip"]; mutations.append(duplicate)
        var missing = original
        var providers = try #require(original["providers"] as? [[String: Any]])
        providers[0]["environments"] = []; missing["providers"] = providers; mutations.append(missing)
        var unknown = original
        providers = try #require(original["providers"] as? [[String: Any]])
        var packages = try #require(providers[0]["packages"] as? [[String: Any]])
        packages[0]["environmentId"] = "unknown"; providers[0]["packages"] = packages
        unknown["providers"] = providers; mutations.append(unknown)
        var weak = original
        var target = try #require(original["target"] as? [String: Any])
        target["id"] = "short"; weak["target"] = target; mutations.append(weak)
        for object in mutations {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(SnapshotDocument.self, from: JSONSerialization.data(withJSONObject: object)) }
        }
    }
    @Test func diffRejectsWeakReplacedAndMixedIdentity() {
        let old = snapshot(target: identity())
        for new in [snapshot(target: identity("replacement")), snapshot(target: identity(verified: false)), snapshot()] {
            let diff = SnapshotDiffer.compare(before: old, after: new, beforeFile: "old", afterFile: "new")
            #expect(diff.changes.isEmpty)
            #expect(diff.incomparable.first?.reason == .targetIdentity)
        }
        let diff = SnapshotDiffer.compare(before: old, after: snapshot(version: "2", target: identity()), beforeFile: "old", afterFile: "new")
        #expect(diff.summary.changed == 1)
    }
    @Test func inMemoryDiffRejectsForgedHostAndMissingSessionEvidence() {
        let old = snapshot(target: identity())
        let forged = TargetIdentity(kind: "host", id: "host", name: "host", platform: "Linux/arm64", verified: true)
        for target in [forged, identity(user: nil), identity(session: nil), identity(state: "stopped")] {
            let value = snapshot(target: target)
            let diff = SnapshotDiffer.compare(before: value, after: value, beforeFile: "a", afterFile: "b")
            #expect(diff.changes.isEmpty)
            #expect(diff.incomparable.first?.reason == .targetIdentity)
        }
        let restarted = SnapshotDiffer.compare(before: old, after: snapshot(target: identity(session: "new-session")), beforeFile: "a", afterFile: "b")
        #expect(restarted.incomparable.first?.reason == .targetIdentity)
    }
    @Test func missingDependenciesPreserveVersionComparisonAndStoreErrorsKeepPath() throws {
        let result = try EnvironmentComparisonDocument(snapshots: [snapshot(target: identity()), snapshot(version: "2", target: identity(dependenciesComplete: false))], files: ["a", "b"], role: "tests")
        let diff = SnapshotDiffer.compare(before: snapshot(target: identity()), after: snapshot(version: "2", target: identity(dependenciesComplete: false)), beforeFile: "a", afterFile: "b")
        #expect(diff.summary.changed == 1)
        #expect(diff.incomparable.first?.detail?.contains("Dependency coverage incomplete") == true)
        #expect(result.pairs[0].differences.contains { $0.category == "version" })
        #expect(result.pairs[0].incomparable.contains { $0.contains("dependency coverage incomplete") })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let invalid = SnapshotDocument(scope: [], providers: [], target: identity())
        try SnapshotStore.save(invalid, to: url)
        do { _ = try SnapshotStore.load(from: url); Issue.record("Expected invalid document") }
        catch SnapshotError.invalidDocument(let file, _) { #expect(file == url.path) }
    }
    @Test func coreDoctorRejectsTargetPathsBeforeCheckingFiles() {
        // The path is deliberately absent; target checks must not classify it as missing.
        let value = snapshot(path: "/sweeppkg-fixture-missing/guest", target: identity())
        let checked = BrokenPathChecker.check(snapshot: value)
        #expect(checked.summary.checkedPackages == 0)
        #expect(checked.summary.checkedEnvironments == 0)
        #expect(checked.issues.map(\.issue) == [.unsupportedTarget])
        let document = DoctorDocument(snapshot: value, snapshotFile: "guest.json")
        #expect(document.summary == checked.summary)
        #expect(document.issues == checked.issues)
        let host = BrokenPathChecker.check(snapshot: snapshot(path: "/sweeppkg-fixture-missing/host"))
        #expect(host.summary.checkedPackages == 1)
        #expect(host.issues.contains { $0.issue == .missingInstallPath })
    }
    @Test func roleComparisonAlignsPathsAndIsolatesFailure() throws {
        let old = snapshot(target: identity())
        let new = snapshot(path: "/opt/venv", version: "2", target: identity("another"))
        let result = try EnvironmentComparisonDocument(snapshots: [old, new], files: ["a", "b"], role: "tests")
        #expect(result.pairs.count == 1)
        #expect(result.pairs[0].differences.filter { $0.category == "version" }.count == 1)
        #expect(!result.pairs[0].differences.contains { $0.category == "unique" })
        let failed = try EnvironmentComparisonDocument(snapshots: [old, snapshot(failed: true)], files: ["a", "b"], role: "tests")
        #expect(failed.pairs[0].differences.isEmpty)
        #expect(!failed.pairs[0].incomparable.isEmpty)
        let triple = try EnvironmentComparisonDocument(snapshots: [old, new, old], files: ["a", "b", "c"], role: "tests")
        #expect(triple.pairs.count == 3)
    }
}
