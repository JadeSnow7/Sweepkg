import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum CachePlatform: String, Sendable {
    case macos, linux
    #if os(Linux)
    public static let current = Self.linux
    #else
    public static let current = Self.macos
    #endif
}

public enum CacheFilter: String, CaseIterable, Sendable, Encodable {
    case all
    case packageCache = "package_cache"
    case aiCache = "ai_cache"
    case aiData = "ai_data"
}

struct CacheRule: Sendable {
    let name: String
    let ecosystem: String
    let category: DiskCategory
    let path: String
    let suggestedCommand: String

    enum Policy: Sendable {
        case standard, gradleTemp, pnpmStore
        case npx(String)
        case versionedStore(Int, active: Int?)
    }
    var policy: Policy = .standard

    var isCacheUnit: Bool {
        switch policy {
        case .standard, .pnpmStore: false
        case .gradleTemp, .npx, .versionedStore: true
        }
    }

    func assessment(processes: [String]?, complete: Bool, protection: ContentProtectionScanner?) -> (grade: SafetyGrade, reasons: [String]) {
        var safe = category != .aiData && complete && processes?.isEmpty == true
        var reasons = [category == .aiData ? "Known user data location; review the contents before removal"
                                         : "Known cache location; the tool can recreate its contents"]
        switch policy {
        case .gradleTemp:
            if let protection {
                if protection.hasProtectedContent || !protection.isComplete {
                    safe = false
                    reasons = protection.reasons
                }
            } else {
                safe = false
                reasons = ["Content scan unavailable"]
            }
        case .npx(let key):
            let valid = key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
            if key.isEmpty || key.hasPrefix("-") || !valid {
                safe = false
                reasons.append("Unusual npx cache identifier; review the directory name")
            }
        case .versionedStore(let version, let active):
            if let active {
                if active == version {
                    reasons.append("Matches active pnpm v\(version)")
                } else {
                    safe = false
                    reasons.append("Store version v\(version) does not match active pnpm v\(active); 'pnpm store prune' will not prune this directory")
                }
            } else {
                safe = false
                reasons.append("Cannot verify active pnpm version for store v\(version)")
            }
        case .standard, .pnpmStore: break
        }
        if !complete { reasons.append("Incomplete measurement") }
        if let reason = ProcessActivityChecker.reason(processes) { reasons.append(reason) }
        return (safe ? .safe : .caution, reasons)
    }
}

struct CacheCatalog {
    let home: String
    let rules: [CacheRule]

    static func directoryRemovalCommand(_ path: String) -> String { "rm -rf " + shellQuote(path) }

    init(homeDirectory: String, platform: CachePlatform) {
        let home = canonicalPath(homeDirectory) ?? URL(fileURLWithPath: homeDirectory).path
        self.home = home
        let mac = platform == .macos
        let caches = mac ? "Library/Caches/" : ".cache/"
        var rules = [CacheRule]()
        func add(_ category: DiskCategory, _ name: String, _ ecosystem: String, _ relative: String, _ command: String? = nil,
                 policy: CacheRule.Policy = .standard) {
            let path = URL(fileURLWithPath: home).appendingPathComponent(relative).path
            rules.append(.init(name: name, ecosystem: ecosystem, category: category, path: path,
                               suggestedCommand: command ?? Self.directoryRemovalCommand(path), policy: policy))
        }
        add(.packageCache, "Homebrew Cache", "homebrew", caches + (mac ? "Homebrew" : "homebrew"), "brew cleanup --prune=all")
        add(.packageCache, "npm Cache", "npm", ".npm/_cacache", "npm cache clean --force")
        add(.packageCache, "pnpm Store", "pnpm", mac ? "Library/pnpm/store" : ".local/share/pnpm/store", "pnpm store prune", policy: .pnpmStore)
        add(.packageCache, "Yarn Cache", "yarn", caches + (mac ? "Yarn" : "yarn"), "yarn cache clean")
        add(.packageCache, "pip Cache", "pip", caches + "pip", "python3 -m pip cache purge")
        add(.packageCache, "uv Cache", "uv", ".cache/uv", "uv cache clean")
        add(.packageCache, "Cargo Registry Cache", "cargo", ".cargo/registry/cache")
        add(.packageCache, "Cargo Registry Src", "cargo", ".cargo/registry/src")
        add(.packageCache, "SwiftPM Cache", "swiftpm", caches + "org.swift.swiftpm")
        add(.packageCache, "Gradle Caches", "gradle", ".gradle/caches")
        add(.packageCache, "Node-gyp Cache", "node-gyp", caches + "node-gyp")
        add(.packageCache, "Electron Cache", "electron", caches + "electron")
        add(.packageCache, "Go Build Cache", "go", caches + "go-build", "go clean -cache")
        add(.packageCache, "Gradle Temp Files", "gradle", ".gradle/.tmp", policy: .gradleTemp)
        if mac {
            add(.packageCache, "Xcode DerivedData", "xcode", "Library/Developer/Xcode/DerivedData")
            add(.packageCache, "CocoaPods Cache", "cocoapods", caches + "CocoaPods", "pod cache clean --all")
            add(.aiCache, "Windsurf Updater", "windsurf", caches + "com.exafunction.windsurf.ShipIt")
            add(.aiCache, "T3 Code Updater", "t3", caches + "t3code-updater")
        }
        add(.aiCache, "Codex Runtimes Cache", "codex", ".cache/codex-runtimes")
        add(.aiCache, "Codex Cache", "codex", ".codex/cache")
        add(.aiCache, "Playwright Browsers", "playwright", caches + "ms-playwright")
        add(.aiCache, "Playwright MCP Cache", "playwright", caches + "ms-playwright-mcp")
        add(.aiData, "Antigravity Browser Profile", "antigravity", ".gemini/antigravity-browser-profile")
        add(.aiData, "Gemini / Antigravity Tasks", "gemini", ".gemini/tasks")
        add(.aiData, "Antigravity Backup", "antigravity", ".gemini/antigravity-backup")
        add(.aiData, "Codex Sessions", "codex", ".codex/sessions")
        add(.aiData, "Codex Archived Sessions", "codex", ".codex/archived_sessions")
        add(.aiData, "Codex Visualizations", "codex", ".codex/visualizations")
        add(.aiData, "Codex Packages", "codex", ".codex/packages")
        add(.aiData, "Claude Code Projects", "claude", ".claude/projects")
        add(.aiData, "T3 Code Userdata", "t3", ".t3/userdata")
        add(.aiData, "HuggingFace Models", "huggingface", ".cache/huggingface")
        add(.aiData, "Ollama Models", "ollama", ".ollama/models")
        add(.aiData, "LM Studio Models", "lm-studio", ".cache/lm-studio/models")
        self.rules = rules
    }

    // Validate every component before listing a cache or scanning its contents.
    func isDirectory(_ path: String, warnings: inout Set<String>) -> Bool {
        var current = home
        for component in path.dropFirst(home.count).split(separator: "/") {
            current = (current as NSString).appendingPathComponent(String(component))
            guard let info = fileInfo(current) else {
                if errno != ENOENT { warnings.insert("Cannot inspect: " + current) }
                return false
            }
            guard info.st_mode & S_IFMT == S_IFDIR else {
                warnings.insert("Skipped non-directory: " + current)
                return false
            }
        }
        return true
    }

    private func children(_ path: String, boundary: String?, warnings: inout Set<String>) -> [String] {
        guard isDirectory(path, warnings: &warnings) else { return [] }
        // A scoped subtree already names the matching key/version. Do not list siblings
        // in a parent directory that is outside the requested root.
        if let boundary, !containsPath(boundary, path) {
            guard containsPath(path, boundary),
                  let component = boundary.dropFirst(path.count).split(separator: "/").first else { return [] }
            return [String(component)]
        }
        do {
            return try directoryNames(at: path).filter { name in
                guard let info = fileInfo(path + "/" + name) else {
                    warnings.insert("Cannot inspect: " + path + "/" + name)
                    return false
                }
                return info.st_mode & S_IFMT == S_IFDIR
            }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        } catch {
            warnings.insert("Cannot read directory: " + path)
            return []
        }
    }

    func resolvedRules(pnpmVersion: @Sendable () -> Int?, warnings: inout Set<String>, boundary: String? = nil,
                       matching: (DiskCategory, String) -> Bool) -> [CacheRule] {
        var selected = [CacheRule]()
        for rule in rules where matching(rule.category, rule.path) {
            guard case .pnpmStore = rule.policy else {
                selected.append(rule)
                continue
            }
            let versions = children(rule.path, boundary: boundary, warnings: &warnings).compactMap { name -> (name: String, major: Int)? in
                let digits = name.dropFirst()
                guard name.first == "v", digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let major = Int(digits), major > 0 else { return nil }
                return (name, major)
            }
            guard !versions.isEmpty else {
                selected.append(rule)
                continue
            }
            let relevant = versions.filter { matching(rule.category, rule.path + "/" + $0.name) }
            guard !relevant.isEmpty else { continue }
            let includesVersion = boundary.map { root in
                relevant.contains { containsPath(root, rule.path + "/" + $0.name) }
            } ?? true
            let active = includesVersion ? pnpmVersion() : nil
            for (name, major) in relevant {
                selected.append(.init(name: "pnpm Store (\(name))", ecosystem: rule.ecosystem, category: rule.category,
                                      path: rule.path + "/" + name, suggestedCommand: rule.suggestedCommand,
                                      policy: .versionedStore(major, active: active)))
            }
        }
        let npx = (home as NSString).appendingPathComponent(".npm/_npx")
        if matching(.packageCache, npx) {
            for key in children(npx, boundary: boundary, warnings: &warnings) where matching(.packageCache, npx + "/" + key) {
                selected.append(.init(name: "npx Cache (\(key))", ecosystem: "npm", category: .packageCache,
                                      path: npx + "/" + key, suggestedCommand: "npm cache npx rm " + shellQuote(key),
                                      policy: .npx(key)))
            }
        }
        return selected
    }

    static func systemPnpmVersion() -> Int? {
        guard let pnpm = ToolLocator.find("pnpm") else { return nil }
        var environment = ToolLocator.packageFinderEnvironment
        environment["COREPACK_ENABLE_NETWORK"] = "0"
        environment["COREPACK_ENABLE_AUTO_PIN"] = "0"
        environment["npm_config_manage_package_manager_versions"] = "false"
        let result = ProcessRunner(config: .init(maxOutputSize: 1024, timeout: 3))
            .execute(pnpm.path, ["--version"], environment)
        guard result.reason == .exit, result.exitCode == 0, !result.stdoutTruncated, !result.outputMayBeIncomplete,
              let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        return pnpmMajor(output)
    }

    static func pnpmMajor(_ output: String) -> Int? {
        let major = output.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0 != "." }
        guard major.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(major), value > 0 else { return nil }
        return value
    }
}
