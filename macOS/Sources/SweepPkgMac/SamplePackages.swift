import Foundation
import SweepPkgCore
import SweepPkgPresentation

/// Feed ordinary scan results and actual local metadata through the same analyzer as
/// sweep-pkg agent graph. The sample runner never starts a package manager.
enum SamplePackages {
    private struct Spec {
        let name: String
        let version: String
        let dependencies: [String]

        init(_ name: String, _ version: String, _ dependencies: String...) {
            self.name = name
            self.version = version
            self.dependencies = dependencies
        }
    }

    private static let brew: [Spec] = [
        Spec("node", "22.14.0", "openssl", "libuv", "icu4c"),
        Spec("openssl", "3.4.1", "ca-certificates"), Spec("libuv", "1.50.0"),
        Spec("icu4c", "76.1"), Spec("ca-certificates", "2025.1"),
    ]
    private static let environments: [(id: String, label: String, packages: [Spec])] = [
        ("web", "Web", [
            Spec("vite", "6.2.0", "esbuild", "rollup", "postcss"),
            Spec("esbuild", "0.25.0"), Spec("rollup", "4.34.8", "picomatch"),
            Spec("postcss", "8.5.3", "nanoid", "picocolors"), Spec("nanoid", "5.1.2"),
            Spec("picomatch", "4.0.2"), Spec("picocolors", "1.1.1"), Spec("typescript", "5.8.2"),
        ]),
        ("studio", "Studio", [
            Spec("vite", "5.4.0", "esbuild", "rollup"), Spec("esbuild", "0.23.1"),
            Spec("rollup", "4.22.0"), Spec("vue", "3.5.1", "compiler-core", "runtime-dom"),
            Spec("compiler-core", "3.5.1"), Spec("runtime-dom", "3.5.1"),
        ]),
    ]

    static func populate(root: URL, folder: (URL) throws -> Void, write: (URL, Data) throws -> Void) throws {
        let brewRoot = root.appending(path: "brew")
        try folder(brewRoot)
        for (index, spec) in brew.enumerated() {
            let install = brewRoot.appending(path: spec.name)
            try folder(install)
            try write(install.appending(path: "library"), Data(repeating: 3, count: 196_608 / (index + 1)))
        }
        let bin = brewRoot.appending(path: "node/bin")
        try folder(bin)
        try write(bin.appending(path: "npm"), Data("synthetic runtime marker".utf8))
        for environment in environments {
            let directory = root.appending(path: environment.id)
            try folder(directory)
            for (index, spec) in environment.packages.enumerated() {
                let install = directory.appending(path: spec.name)
                try folder(install)
                let dependencies = Dictionary(uniqueKeysWithValues: spec.dependencies.map { ($0, "*") })
                let metadata = try JSONSerialization.data(withJSONObject: [
                    "name": spec.name, "version": spec.version, "dependencies": dependencies,
                ], options: .sortedKeys)
                try write(install.appending(path: "package.json"), metadata)
                try write(install.appending(path: "index.js"), Data(repeating: 9, count: 163_840 / (index + 1)))
            }
        }
    }

    private struct Metadata: CommandRunning {
        func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult {
            let formulas: [[String: Any]] = brew.map {
                ["name": $0.name, "dependencies": $0.dependencies, "installed": [["version": $0.version]]]
            }
            let data = try? JSONSerialization.data(withJSONObject: ["formulae": formulas], options: .sortedKeys)
            return CommandResult(exitCode: data == nil ? 1 : 0, terminationStatus: 0, stdout: data ?? Data(),
                                 stderr: Data(), stdoutTruncated: false, stderrTruncated: false,
                                 outputMayBeIncomplete: false, reason: .exit)
        }
    }

    static func read(root: URL) async throws -> PackageProjection {
        let formulas = brew.map { spec in
            Package(name: spec.name, version: spec.version, providerID: "homebrew_formula",
                    installPath: root.appending(path: "brew/" + spec.name).path, instanceId: "sample:brew:" + spec.name)
        }
        let envs = environments.map { environment in
            let packages = environment.packages.map { spec in
                Package(name: spec.name, version: spec.version, providerID: "npm",
                        installPath: root.appending(path: environment.id + "/" + spec.name).path,
                        environmentId: environment.id, environmentLabel: environment.label,
                        instanceId: "sample:\(environment.id):\(spec.name)")
            }
            return EnvironmentScanResult(id: environment.id, label: environment.label, kind: .custom,
                                         executablePath: root.appending(path: "brew/node/bin/npm").path,
                                         status: .ok, packages: packages)
        }
        let unknown = Package(name: "Orchid Tools", version: "2.0", providerID: "homebrew_cask",
                              instanceId: "sample:cask:orchid")
        let scans: [PackageScanResult] = [
            .init(providerID: "homebrew_formula", displayName: "Homebrew", status: .ok, packages: formulas,
                  executablePath: "synthetic-brew"),
            .init(providerID: "npm", displayName: "npm", status: .ok, packages: envs.flatMap(\.packages), environments: envs),
            .init(providerID: "homebrew_cask", displayName: "Cask", status: .ok, packages: [unknown]),
        ]
        let analyzer = PackageGraphAnalyzer(collector: DependencyCollector(runner: Metadata()))
        return PackageProjection(try await analyzer.observe(results: scans))
    }
}
