import Foundation
import XCTest

struct CLIResult {
    let status: Int32
    let stdout: String
    let stderr: String

    func jsonObject(file: StaticString = #filePath, line: UInt = #line) throws -> [String: Any] {
        XCTAssertEqual(status, 0, stderr, file: file, line: line)
        XCTAssertEqual(stderr, "", file: file, line: line)
        XCTAssertTrue(stdout.hasSuffix("\n"), file: file, line: line)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any], file: file, line: line)
    }
}

final class CLIFixture {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var calls: URL { directory.appendingPathComponent("calls") }

    static var restrictedProbes: Bool {
        #if os(macOS)
        ProcessInfo.processInfo.environment["SWEEPPKG_SCOPED_TESTS"] == "1"
        #else
        false
        #endif
    }

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        for name in [".sweep-test-home", ".sweep-test-tmp"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        try script("brew", """
            case "$*" in
              'list --formula --versions') printf '%s\\n' 'zeta 1' 'OpenSSL 2 10' ;;
              'list --cask --versions') exit 0 ;;
              '--prefix') echo /brew ;;
              *) exit 99 ;;
            esac
            """)
        try installNpmPackages(["typescript": [:]])
        try script("python3", "printf '%s\\n' 'fixture error' 'second line' >&2; exit 23")
        try script("gem", "exit 0")
        try script("cargo", "exit 0")
        try script("uv", "exit 0")
        try script("docker", "exit 99")
        try script("limactl", "exit 99")
    }

    func installNpmPackages(_ packages: [String: [String: String]]) throws {
        let root = directory.appendingPathComponent("node_modules")
        for (name, dependencies) in packages {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: ["dependencies": dependencies])
                .write(to: path.appendingPathComponent("package.json"))
        }
        let installed = packages.mapValues { _ in ["version": "5"] }
        let listing = try JSONSerialization.data(withJSONObject: ["dependencies": installed])
        try listing.write(to: directory.appendingPathComponent("npm-list.json"))
        try script("npm", """
            case "$*" in
              'ls -g --depth=0 --json') /bin/cat '\(directory.path)/npm-list.json' ;;
              'root -g') echo '\(root.path)' ;;
              *) exit 99 ;;
            esac
            """)
    }

    func script(_ name: String, _ body: String) throws {
        let url = directory.appendingPathComponent(name)
        let source = "#!/bin/sh\necho '\(name)' \"$@\" >> \"$SWEEP_TEST_CALLS\"\n" + body + "\n"
        try source.write(to: url, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func run(_ arguments: [String], environment: [String: String] = [:], onStart: ((Process) -> Void)? = nil) throws -> CLIResult {
        #if os(macOS)
        let testBundle = Bundle(for: SweepPkgCLITests.self).bundleURL
        #else
        let testBundle = URL(fileURLWithPath: CommandLine.arguments[0])
        #endif
        let process = Process()
        let executable = testBundle.deletingLastPathComponent().appendingPathComponent("sweep-pkg")
        #if os(macOS)
        let packageCommands: Set<String> = ["providers", "list", "search", "doctor", "manifest", "ops", "deps", "duplicates", "size", "graph", "reclaim"]
        let discoversPackages = arguments.first.map(packageCommands.contains) == true
            || arguments.prefix(2).elementsEqual(["snapshot", "save"])
            || arguments.prefix(2).elementsEqual(["agent", "graph"])
        let scoped = Self.restrictedProbes
        if discoversPackages || scoped {
            // macOS disallows nested sandbox-exec. Combine both restrictions in one child profile.
            var profile = """
                (version 1)
                (allow default)
                (deny network-outbound (remote tcp) (remote udp))
                """
            if scoped {
                profile += "\n" + """
                    (deny process-exec (literal "/usr/sbin/diskutil") (literal "/usr/sbin/lsof") (literal "/bin/ps") (literal "/usr/bin/top"))
                    """
            }
            // Scope every fixture child, including reclaim, which can discover tools even
            // when passed an explicit project root. A command allowlist would miss new paths.
            profile += "\n" + #"""
                (deny file-read* (subpath "/opt/homebrew") (subpath "/usr/local/bin") (subpath "/usr/local/lib/node_modules") (subpath "/usr/local/Cellar") (subpath "/usr/local/Caskroom") (subpath "/opt/local/bin") (subpath "/usr/pkg/bin") (literal "/usr/bin/gem") (regex #"^/usr/bin/python3([.][0-9]+)?$"))
                (deny process-exec (subpath "/opt/homebrew") (subpath "/usr/local/bin") (subpath "/opt/local/bin") (subpath "/usr/pkg/bin") (literal "/usr/bin/gem") (regex #"^/usr/bin/python3([.][0-9]+)?$"))
                """#
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            process.arguments = ["-p", profile, executable.path] + arguments
        } else {
            process.executableURL = executable
            process.arguments = arguments
        }
        #else
        process.executableURL = executable
        process.arguments = arguments
        #endif
        process.currentDirectoryURL = directory
        var env: [String: String] = ["PATH": directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                               "HOME": directory.appendingPathComponent(".sweep-test-home").path,
                               "TMPDIR": directory.appendingPathComponent(".sweep-test-tmp").path + "/",
                               "SWEEP_TEST_CALLS": calls.path,
                               "SWEEP_PKG_STATE_DIR": directory.appendingPathComponent("state").path,
                               "SWEEP_PKG_REGISTRY_PATH": directory.appendingPathComponent("registry.json").path].merging(environment) { _, value in value }
        env["CFFIXED_USER_HOME"] = env["HOME"]
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        // Drain stdout while the child runs. A separate stderr file cannot fill a second pipe.
        let stdout = Pipe()
        let stderr = directory.appendingPathComponent("stderr")
        try Data().write(to: stderr)
        let errors = try FileHandle(forWritingTo: stderr)
        process.standardOutput = stdout
        process.standardError = errors
        try process.run()
        onStart?(process)
        let output = try stdout.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try errors.close()
        return CLIResult(
            status: process.terminationStatus,
            stdout: try XCTUnwrap(String(data: output, encoding: .utf8)),
            stderr: try String(contentsOf: stderr, encoding: .utf8)
        )
    }
}
