import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

// All metadata reads are bounded regular-file reads beneath an anchored directory.
// Environment links are resolved once, inside the explicitly requested scope.
struct ImpactFiles {
    let root: String
    func directory(_ path: String) throws -> Int32 {
        guard containsPath(root, path) else { throw ProjectReadError.unreadable }
        var fd = open(root, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ProjectReadError.unreadable }
        var base = stat()
        guard fstat(fd, &base) == 0 else { close(fd); throw ProjectReadError.unreadable }
        let suffix = path == root ? "" : String(path.dropFirst(root == "/" ? 1 : root.count + 1))
        for part in suffix.split(separator: "/") {
            guard part != ".", part != ".." else { close(fd); throw ProjectReadError.unreadable }
            let next = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw ProjectReadError.unreadable }
            fd = next
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == base.st_dev, info.st_mode & 0o444 != 0 else {
                close(fd); throw ProjectReadError.unreadable
            }
        }
        return fd
    }
    func read(_ path: String, maximum: Int = 1_048_576) throws -> Data {
        let url = URL(fileURLWithPath: path)
        let fd = try directory(url.deletingLastPathComponent().path)
        defer { close(fd) }
        return try ProjectMarkerReader.readMarker(url.lastPathComponent, fd: fd, maximum: maximum)
    }
    func names(_ path: String) throws -> [String] {
        let fd = try directory(path)
        guard let stream = fdopendir(fd) else { close(fd); throw ProjectReadError.unreadable }
        defer { closedir(stream) }
        var names = [String]()
        errno = 0
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout.size(ofValue: entry.pointee.d_name)) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
            guard names.count <= 10_000 else { throw ProjectReadError.unreadable }
            errno = 0
        }
        guard errno == 0 else { throw ProjectReadError.unreadable }
        return names.sorted()
    }
    func regular(_ path: String) throws {
        let url = URL(fileURLWithPath: path)
        let fd = try directory(url.deletingLastPathComponent().path)
        defer { close(fd) }
        var parent = stat()
        var info = stat()
        guard fstat(fd, &parent) == 0,
              fstatat(fd, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_dev == parent.st_dev else { throw ProjectReadError.unreadable }
    }
    static func explicit(_ input: String, maximum: Int = 8_388_608) throws -> Data {
        guard !input.isEmpty, !input.utf8.contains(0) else { throw ProjectReadError.unreadable }
        let url = URL(fileURLWithPath: input)
        guard let parent = canonicalPath(url.deletingLastPathComponent().path) else { throw ProjectReadError.unreadable }
        let data = try ImpactFiles(root: parent).read(parent + "/" + url.lastPathComponent, maximum: maximum)
        try StrictJSON.validateTokens(in: data)
        try uniqueJSONKeys(data)
        return data
    }
    // JSONDecoder accepts duplicate object keys. Reject them before decoding identity-bearing inputs.
    static func uniqueJSONKeys(_ data: Data) throws {
        guard let text = String(data: data, encoding: .utf8) else { throw ProjectReadError.unreadable }
        let bytes = Array(text.utf8)
        var index = 0
        func space() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
        func string(key: Bool) throws -> String? {
            guard index < bytes.count, bytes[index] == 34 else { throw ProjectReadError.unreadable }
            let start = index; index += 1
            while index < bytes.count {
                let byte = bytes[index]; index += 1
                if byte == 92 { guard index < bytes.count else { throw ProjectReadError.unreadable }; index += 1 }
                else if byte == 34 {
                    return key ? try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) : nil
                }
            }
            throw ProjectReadError.unreadable
        }
        func value(depth: Int) throws {
            guard depth <= 64 else { throw ProjectReadError.unreadable }
            space()
            guard index < bytes.count else { throw ProjectReadError.unreadable }
            let token = bytes[index]
            if token == 34 { _ = try string(key: false); return }
            if token == 123 || token == 91 {
                index += 1; space()
                let end: UInt8 = token == 123 ? 125 : 93
                var keys = Set<String>()
                if index < bytes.count, bytes[index] == end { index += 1; return }
                while index < bytes.count {
                    if token == 123 {
                        let key = try string(key: true)!
                        guard keys.insert(key).inserted else { throw ProjectReadError.unreadable }
                        space()
                        guard index < bytes.count, bytes[index] == 58 else { throw ProjectReadError.unreadable }
                        index += 1
                    }
                    try value(depth: depth + 1); space()
                    guard index < bytes.count else { throw ProjectReadError.unreadable }
                    if bytes[index] == end { index += 1; return }
                    guard bytes[index] == 44 else { throw ProjectReadError.unreadable }
                    index += 1; space()
                }
                throw ProjectReadError.unreadable
            }
            let start = index
            while index < bytes.count && ![9, 10, 13, 32, 44, 93, 125].contains(bytes[index]) { index += 1 }
            guard index > start else { throw ProjectReadError.unreadable }
        }
        try value(depth: 0); space()
        guard index == bytes.count else { throw ProjectReadError.unreadable }
    }
}

struct ImpactInstalled {
    var package: Package
    var dependencies: [String]
    var resources: [String]
    var source: String
}
struct ImpactEnvironment {
    var id: String
    var root: String
    var provider: String
    var executable: String
    var packages: [ImpactInstalled]
    var complete: Bool
    var projects: [String]
}
struct ImpactInventory {
    var environments = [ImpactEnvironment]()
    var gaps = [ResourceReportGap]()
    let files: ImpactFiles
    let home: String
    let arch = HostInfo.current().arch

    static func name(_ value: String, provider: String = "pip") -> Bool {
        value.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_.+\-]*/) != nil ||
            (["homebrew_formula", "homebrew_cask"].contains(provider) && value.wholeMatch(of: /(?:[A-Za-z0-9_][A-Za-z0-9_.\-]*\/){0,2}[A-Za-z0-9_][A-Za-z0-9_.+@\-]*/) != nil) ||
            (provider == "npm" && value.wholeMatch(of: /@[A-Za-z0-9_][A-Za-z0-9_.\-]*\/[A-Za-z0-9_][A-Za-z0-9_.\-]*/) != nil)
    }
    static func version(_ value: String) -> Bool { value.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._+,!~\-]*/) != nil }
    mutating func gap(_ code: String, _ subject: String, _ reason: String) {
        gaps.append(.init(code: code, subject: subject, reason: reason))
    }
    mutating func scan(projects: [InspectedProject]) {
        for project in projects {
            for (leaf, provider) in [(".venv", "pip"), ("node_modules", "npm")] {
                let candidate = project.root + "/" + leaf
                var info = stat()
                guard lstat(candidate, &info) == 0 else { continue }
                guard let root = canonicalPath(candidate), containsPath(files.root, root) else {
                    gap("environment_out_of_scope", candidate, "Environment link is missing or leaves the requested root."); continue
                }
                if let index = environments.firstIndex(where: { $0.root == root && $0.provider == provider }) {
                    environments[index].projects.append(project.root); continue
                }
                do {
                    let fd = try files.directory(root); close(fd)
                    let id = EnvironmentID.make(kind: provider == "pip" ? .venv : .custom,
                        normalizedRootPath: PathNormalizer(homeDir: home).normalize(root), arch: arch)
                    let before = gaps.count
                    let packages = provider == "pip" ? try pip(root: root, id: id) : try npm(root: root, id: id)
                    let executable = provider == "pip" ? root + "/bin/python3" : ""
                    environments.append(.init(id: id, root: root, provider: provider, executable: executable,
                        packages: packages, complete: gaps.count == before, projects: [project.root]))
                } catch {
                    gap("environment_scan_failed", candidate, "Static environment metadata could not be read completely.")
                }
            }
        }
    }
    private mutating func pip(root: String, id: String) throws -> [ImpactInstalled] {
        _ = try files.read(root + "/pyvenv.cfg", maximum: 65_536)
        var installed = [ImpactInstalled]()
        var sites = [String]()
        for library in ["lib", "lib64"] where FileManager.default.fileExists(atPath: root + "/" + library) {
            guard let base = canonicalPath(root + "/" + library), containsPath(root, base) else { throw ProjectReadError.unreadable }
            for name in try files.names(base) where name.wholeMatch(of: /python[0-9]+\.[0-9]+/) != nil {
                let site = base + "/" + name + "/site-packages"
                if FileManager.default.fileExists(atPath: site) { sites.append(site) }
            }
        }
        guard !sites.isEmpty else { throw ProjectReadError.unreadable }
        for site in Set(sites).sorted() {
            for entry in try files.names(site) where entry.hasSuffix(".dist-info") {
                let source = site + "/" + entry + "/METADATA"
                do {
                    let text = String(decoding: try files.read(source), as: UTF8.self)
                    var headers = [String: [String]]()
                    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                        if line.isEmpty || line == "\r" { break }
                        guard let colon = line.firstIndex(of: ":") else { throw ProjectReadError.unreadable }
                        let key = line[..<colon].lowercased()
                        headers[key, default: []].append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    guard let name = headers["name"]?.only, Self.name(name), let version = headers["version"]?.only, Self.version(version) else { throw ProjectReadError.unreadable }
                    var dependencies = [String]()
                    for value in headers["requires-dist"] ?? [] {
                        let name = String(value.prefix { !$0.isWhitespace && !"[<>=!~(@;".contains($0) })
                        guard Self.name(name), !value.contains(";"), !value.contains("@"), !value.contains("[") else {
                            gap("dependency_requirement_unverified", source, "A conditional, extra or dynamic dependency could not be resolved statically."); continue
                        }
                        dependencies.append(name)
                    }
                    let identity = PackageIdentity.make(providerID: "pip", name: name, version: version,
                        normalizedPath: PathNormalizer(homeDir: home).normalize(site), arch: arch)
                    var resources = [String]()
                    let record = site + "/" + entry + "/RECORD"
                    do {
                        let lines = String(decoding: try files.read(record), as: UTF8.self).split(separator: "\n")
                        for line in lines {
                            guard let comma = line.firstIndex(of: ",") else { throw ProjectReadError.unreadable }
                            let relative = String(line[..<comma])
                            guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\""), !relative.utf8.contains(0),
                                  relative.split(separator: "/").allSatisfy({ $0 != ".." && $0 != "." }) else {
                                gap("package_record_unverified", record, "A RECORD path cannot be checked inside this package location."); continue
                            }
                            let path = site + "/" + relative
                            // Opening through the anchor rejects directory links and nonregular entries.
                            try files.regular(path)
                            resources.append(path)
                        }
                    } catch { gap("package_files_unverified", record, "Package file ownership could not be verified from bounded RECORD entries.") }
                    installed.append(.init(package: .init(name: name, version: version, providerID: "pip", installPath: site,
                        environmentId: id, environmentLabel: root, fingerprint: identity.instanceFingerprint, instanceId: identity.canonicalKey),
                        dependencies: dependencies.sorted(), resources: resources.sorted(), source: source))
                } catch { gap("package_metadata_invalid", source, "Package metadata is missing, ambiguous, unreadable or unsupported.") }
            }
        }
        return installed
    }
    private mutating func npm(root: String, id: String) throws -> [ImpactInstalled] {
        var entries = [String]()
        for name in try files.names(root) where !name.hasPrefix(".") {
            if name.hasPrefix("@") {
                for child in try files.names(root + "/" + name) { entries.append(name + "/" + child) }
            } else { entries.append(name) }
        }
        var installed = [ImpactInstalled]()
        for entry in entries {
            let path = root + "/" + entry
            let source = path + "/package.json"
            do {
                let data = try files.read(source)
                try StrictJSON.validateTokens(in: data)
                try ImpactFiles.uniqueJSONKeys(data)
                guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let name = fields["name"] as? String, name == entry, Self.name(name, provider: "npm"),
                      let version = fields["version"] as? String, Self.version(version) else { throw ProjectReadError.unreadable }
                if let value = fields["dependencies"], !(value is [String: Any]) { throw ProjectReadError.unreadable }
                let dependencies = fields["dependencies"] as? [String: Any] ?? [:]
                guard dependencies.keys.allSatisfy({ Self.name($0, provider: "npm") }) else { throw ProjectReadError.unreadable }
                let identity = PackageIdentity.make(providerID: "npm", name: name, version: version,
                    normalizedPath: PathNormalizer(homeDir: home).normalize(path), arch: arch)
                installed.append(.init(package: .init(name: name, version: version, providerID: "npm", installPath: path,
                    environmentId: id, environmentLabel: root, fingerprint: identity.instanceFingerprint, instanceId: identity.canonicalKey),
                    dependencies: dependencies.keys.sorted(), resources: [path], source: source))
            } catch { gap("package_metadata_invalid", source, "Package metadata could not be verified statically.") }
        }
        return installed
    }
}
private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
