import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// A bounded, command-free inventory. No PATH, shell, user registry, npmrc or
/// network fallback. Never descend into projects linked from global installs.
public struct LocalPackageInventory: Sendable {
    public static let providers = ["homebrew_formula", "homebrew_cask", "npm"]
    public static let standard = Self(prefixes: ["/opt/homebrew", "/usr/local"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    })
    let prefixes: [URL]
    var entryLimit = 8_192

    /// Explicit installation roots for embedders and isolated fixtures. This never changes `standard`.
    public init(prefixes: [URL]) { self.prefixes = prefixes }

    public func read(providerIDs: [String]) throws -> [PackageScanResult] {
        guard !providerIDs.isEmpty, Set(providerIDs).isSubset(of: Self.providers) else {
            throw PackageGraphRequestError("Local metadata supports homebrew_formula, homebrew_cask and npm only.")
        }
        return try Self.providers.filter(providerIDs.contains).map { id in
            try Task.checkCancellation()
            let source: any PackageProvider
            let path: String
            switch id {
            case "npm": source = NpmProvider(); path = "lib/node_modules"
            case "homebrew_cask": source = HomebrewCaskProvider(); path = "Caskroom"
            default: source = HomebrewFormulaProvider(); path = "Cellar"
            }
            var reader = Reader(remainingEntries: entryLimit)
            var scans = [PackageScanResult]()
            var seen = Set<String>()
            for prefix in prefixes where seen.insert(prefix.path).inserted {
                try Task.checkCancellation()
                let root = prefix.appendingPathComponent(path)
                let environment = Self.environment(id, prefix)
                do {
                    guard let info = fileInfo(root.path) else {
                        if errno == ENOENT { continue }
                        throw CocoaError(.fileReadNoPermission)
                    }
                    guard info.st_mode & S_IFMT == S_IFDIR, canonicalPath(root.path) == root.path else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    scans.append(try reader.scan(id: id, displayName: source.displayName, environment: environment, root: root))
                } catch is CancellationError { throw CancellationError() }
                catch {
                    let status = PackageScanResult.Status.failed("Cannot read the direct installation directory.")
                    let env = EnvironmentScanResult(id: environment.id, label: environment.label, kind: environment.kind,
                        executablePath: environment.executablePath, rootPath: prefix.path, status: status, isComplete: false)
                    scans.append(.init(providerID: id, displayName: source.displayName, status: status, isComplete: false,
                                       executablePath: environment.executablePath, environments: [env]))
                }
            }
            guard !scans.isEmpty else {
                var absent = PackageScanResult.notInstalled(providerID: id, displayName: source.displayName)
                absent.localDependencies = .init(byInstanceId: [:])
                return absent
            }
            let ok = scans.filter { $0.status == .ok }
            let issues = scans.filter(\.hasIncompleteScan)
            let warning = issues.isEmpty ? nil : "\(issues.count) installation locations had missing, invalid, linked or over-limit metadata."
            var result = PackageScanResult(providerID: id, displayName: source.displayName,
                status: ok.isEmpty ? .failed("No valid local installation metadata was available.") : .ok,
                packages: ok.flatMap(\.packages).sorted(by: ProviderCommand.packageOrder),
                scanDuration: scans.reduce(0) { $0 + $1.scanDuration }, warning: warning, isComplete: issues.isEmpty,
                executablePath: ok.first?.executablePath ?? scans.first?.executablePath, environments: scans.flatMap(\.environments))
            var metadata = [String: PackageDependencyInfo]()
            for scan in ok {
                metadata.merge(scan.localDependencies?.byInstanceId ?? [:], uniquingKeysWith: { first, _ in first })
            }
            result.localDependencies = .init(byInstanceId: metadata)
            return result
        }
    }

    private static func environment(_ provider: String, _ prefix: URL) -> DiscoveredEnvironment {
        // Keep the native Homebrew ID compatible with current-environment scans.
        // Other prefixes retain their own identity even when the native one is absent.
        #if arch(arm64)
        let native = "/opt/homebrew"
        #else
        let native = "/usr/local"
        #endif
        let npm = provider == "npm"
        let kind: EnvironmentKind = npm && prefix.path != "/opt/homebrew" ? .custom : .homebrew
        let label = ["/opt/homebrew", "/usr/local"].contains(prefix.path) ? prefix.path : prefix.lastPathComponent
        return .init(label: label, kind: kind, executablePath: prefix.appendingPathComponent(npm ? "bin/npm" : "bin/brew").path,
                     rootPath: prefix.path, isActive: false, brewPrefix: !npm && prefix.path == native ? native : nil)
    }

    private struct Receipt: Decodable {
        struct Dependency: Decodable {
            let fullName: String
            let declaredDirectly: Bool
            let pkgVersion: String?
            let version: String?
        }
        let installedOnRequest: Bool?
        let runtimeDependencies: [Dependency]

        var info: PackageDependencyInfo {
            var versions = [String: String]()
            for item in runtimeDependencies where item.declaredDirectly {
                guard let name = item.fullName.split(separator: "/").last else { continue }
                versions[String(name)] = item.pkgVersion ?? item.version ?? ""
            }
            return .init(localRequirements: versions, installedOnRequest: installedOnRequest)
        }
    }

    private struct Reader {
        var remainingEntries: Int
        var remainingBytes = 48 * 1_024 * 1_024
        var skipped = 0

        mutating func scan(id: String, displayName: String, environment: DiscoveredEnvironment, root: URL) throws -> PackageScanResult {
            let start = ProcessInfo.processInfo.systemUptime
            let npm = id == "npm"
            skipped = 0
            let executable = environment.executablePath
            var packages = [Package]()
            var dependencies = [String: PackageDependencyInfo]()
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            func append(_ name: String, _ version: String, _ path: URL, _ info: PackageDependencyInfo?) {
                let item = ProviderCommand.installation(entry: .init(name: name, version: version), id: id,
                                                        installPath: path.path, found: environment)
                packages.append(item)
                dependencies[item.analysisKey] = info
            }
            for top in try directories(root) {
                try Task.checkCancellation()
                let name = top.lastPathComponent
                let children: [URL]
                if npm && !name.hasPrefix("@") {
                    children = [top]
                } else {
                    do { children = try directories(top) }
                    catch is CancellationError { throw CancellationError() }
                    catch { skipped += 1; continue }
                }
                for child in children {
                    try Task.checkCancellation()
                    if npm {
                        guard let data = try? readFile(child.appendingPathComponent("package.json")),
                              let manifest = try? npmMetadata(data, local: true), let version = manifest.version,
                              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { skipped += 1; continue }
                        let label = child == top ? name : name + "/" + child.lastPathComponent
                        append(label, version, child, manifest.dependencies)
                    } else {
                        var info: PackageDependencyInfo?
                        if id == "homebrew_formula" {
                            if let data = try? readFile(child.appendingPathComponent("INSTALL_RECEIPT.json")),
                               let receipt = try? decoder.decode(Receipt.self, from: data) { info = receipt.info }
                            else { skipped += 1 }
                        }
                        append(name, child.lastPathComponent, child, info)
                    }
                }
            }
            try Task.checkCancellation()
            packages.sort(by: ProviderCommand.packageOrder)
            let duration = ProcessInfo.processInfo.systemUptime - start
            let warning = skipped == 0 ? nil : "\(skipped) metadata entries were missing, invalid, linked or over the local scan limit."
            let status: PackageScanResult.Status = packages.isEmpty && skipped > 0
                ? .failed("No valid local installation metadata was available.") : .ok
            let env = EnvironmentScanResult(id: environment.id, label: environment.label, kind: environment.kind,
                                            executablePath: executable, rootPath: environment.rootPath, status: status,
                                            packages: packages, scanDuration: duration, warning: warning,
                                            isComplete: skipped == 0, isActive: environment.isActive)
            var scan = PackageScanResult(providerID: id, displayName: displayName, status: status, packages: packages,
                                         scanDuration: duration, warning: warning, isComplete: skipped == 0,
                                         executablePath: executable, environments: [env])
            scan.localDependencies = .init(byInstanceId: dependencies)
            return scan
        }

        private func descriptor(_ url: URL, directory: Bool) throws -> Int32 {
            var flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK
            if directory { flags |= O_DIRECTORY }
            #if os(macOS)
            flags |= O_NOFOLLOW_ANY
            #else
            guard canonicalPath(url.path) == url.path else { throw CocoaError(.fileReadUnknown) }
            flags |= O_NOFOLLOW
            #endif
            let fd = open(url.path, flags)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            return fd
        }

        mutating func directories(_ parent: URL) throws -> [URL] {
            guard remainingEntries > 0 else { throw CocoaError(.fileReadTooLarge) }
            let fd = try descriptor(parent, directory: true)
            defer { close(fd) }
            let names = try directoryNames(descriptor: fd, remaining: &remainingEntries)
            let accepted = names.filter { !$0.hasPrefix(".") }.sorted()
            var result = [URL]()
            for name in accepted {
                try Task.checkCancellation()
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                    skipped += 1
                    continue
                }
                result.append(parent.appendingPathComponent(name, isDirectory: true))
            }
            return result
        }

        mutating func readFile(_ url: URL) throws -> Data {
            let fd = try descriptor(url, directory: false)
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size > 0, info.st_size <= min(2 * 1_024 * 1_024, remainingBytes) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let bytes = Int(info.st_size)
            remainingBytes -= bytes
            guard let data = try handle.read(upToCount: bytes + 1), data.count == bytes else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return data
        }
    }
}
