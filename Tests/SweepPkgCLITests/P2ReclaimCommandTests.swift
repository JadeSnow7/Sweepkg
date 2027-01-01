import Foundation
import XCTest

final class P2ReclaimCommandTests: XCTestCase {
    private func fixture() throws -> CLIFixture {
        let cli = try CLIFixture()
        let root = cli.directory
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: false)
        return cli
    }

    func testEstimateAcceptsExplicitOverlappingSelectionsWithoutChangingFiles() throws {
        let cli = try fixture()
        let root = cli.directory.appendingPathComponent("selected")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("file")
        let data = Data(repeating: 7, count: 65536)
        try data.write(to: file)
        let link = cli.directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let arguments = ["reclaim", "estimate", "--path", root.path, "--path", file.path,
                         "--path", root.path, "--path", link.path + "/"]
        let environment = ["HOME": cli.directory.appendingPathComponent("home").path]
        let result = try cli.run(arguments + ["--json"], environment: environment)
        XCTAssertEqual(result.status, 0, result.stderr)
        guard result.status == 0 else { return }
        let document = try result.jsonObject()
        XCTAssertEqual(document["kind"] as? String, "reclaim_estimate")
        XCTAssertEqual(document["schemaVersion"] as? Int, 2)
        XCTAssertEqual(document["isComplete"] as? Bool, true)
        let targets = try XCTUnwrap(document["targets"] as? [[String: Any]])
        XCTAssertEqual(targets.count, 3)
        let accounting = try XCTUnwrap(document["spaceAccounting"] as? [String: Any])
        XCTAssertNil(accounting["safeFootprintBytes"])
        XCTAssertNotNil(accounting["privateBytes"])
        XCTAssertEqual(accounting["footprintBytes"] as? Int64, document["totalFootprintBytes"] as? Int64)
        let text = try cli.run(arguments + ["--no-color"], environment: environment)
        XCTAssertEqual(text.status, 0, text.stderr)
        XCTAssertTrue(text.stdout.contains("Selected footprint"), text.stdout)
        XCTAssertFalse(text.stdout.lowercased().contains("safe"), text.stdout)
        XCTAssertEqual(try Data(contentsOf: file), data)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), root.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cli.calls.path))
    }

    func testEstimateRequiresPathsAndDoesNotTreatMissingSelectionAsKnownZero() throws {
        let cli = try fixture()
        let environment = ["HOME": cli.directory.appendingPathComponent("home").path]
        XCTAssertEqual(try cli.run(["reclaim", "estimate", "--json"], environment: environment).status, 2)
        let missing = try cli.run(["reclaim", "estimate", "--path", cli.directory.appendingPathComponent("missing").path,
                                   "--json"], environment: environment)
        XCTAssertEqual(missing.status, 0, missing.stderr)
        if missing.status == 0 {
            let document = try missing.jsonObject()
            XCTAssertEqual(document["isComplete"] as? Bool, false)
            let accounting = try XCTUnwrap(document["spaceAccounting"] as? [String: Any])
            XCTAssertNil(accounting["estimatedImmediateReclaimBytes"])
        }
    }

    func testEstimateRetainsEveryHardlinkSelection() throws {
        let cli = try fixture()
        let first = cli.directory.appendingPathComponent("first"), second = cli.directory.appendingPathComponent("second")
        try Data(repeating: 11, count: 65536).write(to: first)
        try FileManager.default.linkItem(at: first, to: second)
        let command = ["reclaim", "estimate", "--path", first.path]
        let environment = ["HOME": cli.directory.appendingPathComponent("home").path]
        let single = try cli.run(command + ["--json"], environment: environment)
        XCTAssertEqual(single.status, 0, single.stderr)
        guard single.status == 0 else { return }
        let one = try single.jsonObject()
        let both = try cli.run(command + ["--path", second.path, "--path", first.path, "--json"], environment: environment).jsonObject()
        let oneSpace = try XCTUnwrap(one["spaceAccounting"] as? [String: Any])
        let bothSpace = try XCTUnwrap(both["spaceAccounting"] as? [String: Any])
        XCTAssertGreaterThan(try XCTUnwrap(oneSpace["retainedSharedBytes"] as? Int64), 0)
        XCTAssertEqual(bothSpace["retainedSharedBytes"] as? Int64, 0)
        XCTAssertEqual(one["totalFootprintBytes"] as? Int64, both["totalFootprintBytes"] as? Int64)
        XCTAssertEqual((both["targets"] as? [[String: Any]])?.count, 2)
        XCTAssertEqual(try Data(contentsOf: first), try Data(contentsOf: second))
    }

    func testCheckpointSavedSummaryIncludesSelectionAccounting() throws {
        let cli = try fixture()
        let file = cli.directory.appendingPathComponent("selected")
        try Data(repeating: 5, count: 65536).write(to: file)
        let saved = try cli.run(["reclaim", "checkpoint", "before.json", "--path", file.path, "--json"],
                                environment: ["HOME": cli.directory.appendingPathComponent("home").path]).jsonObject()
        let accounting = try XCTUnwrap(saved["spaceAccounting"] as? [String: Any])
        XCTAssertNil(accounting["safeFootprintBytes"])
        XCTAssertEqual(accounting["footprintBytes"] as? Int64, saved["totalFootprintBytes"] as? Int64)
        let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: cli.directory.appendingPathComponent("before.json"))) as? [String: Any])
        XCTAssertNotNil(stored["spaceAccounting"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testSymlinkIntermediateSelectionIsMeasuredOrExplicitlyIncomplete() throws {
        let cli = try fixture()
        let parent = cli.directory.appendingPathComponent("parent"), external = cli.directory.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        let file = external.appendingPathComponent("file")
        try Data(repeating: 13, count: 65536).write(to: file)
        try FileManager.default.createSymbolicLink(at: parent.appendingPathComponent("link"), withDestinationURL: external)
        let document = try cli.run(["reclaim", "estimate", "--path", parent.path,
                                    "--path", parent.appendingPathComponent("link/file").path, "--json"],
                                   environment: ["HOME": cli.directory.appendingPathComponent("home").path]).jsonObject()
        let targets = try XCTUnwrap(document["targets"] as? [[String: Any]])
        let nested = try XCTUnwrap(targets.first { ($0["path"] as? String)?.hasSuffix("/link/file") == true })
        XCTAssertTrue((nested["footprintBytes"] as? Int64 ?? 0) > 0 || nested["isComplete"] as? Bool == false)
        if nested["isComplete"] as? Bool == false {
            let accounting = try XCTUnwrap(document["spaceAccounting"] as? [String: Any])
            XCTAssertNil(accounting["estimatedImmediateReclaimBytes"])
        }
        XCTAssertEqual(try Data(contentsOf: file).count, 65536)
    }
}
