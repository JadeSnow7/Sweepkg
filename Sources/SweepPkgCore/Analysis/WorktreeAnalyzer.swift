import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct WorktreeAnalyzer: Sendable {
    private let runner: any CommandRunning
    private let gitPath: String?
    private let homeDirectory: String
    let processChecker: ProcessActivityChecker

    public init(runner: any CommandRunning = ProcessRunner(), gitPath: String? = ToolLocator.find("git")?.path,
                homeDirectory: String = NSHomeDirectory(), processChecker: ProcessActivityChecker = .system) {
        self.runner = runner
        self.gitPath = gitPath
        self.homeDirectory = homeDirectory
        self.processChecker = processChecker
    }

    public func analyze(roots: [String] = [], includeAIRoots: Bool = true, maxDepth: Int = 3,
                        staleDaysThreshold: Int = 14, onlyReclaimable: Bool = false,
                        now: Date = Date()) async -> WorktreesDocument {
        precondition(maxDepth >= 0 && staleDaysThreshold >= 0)
        var scan = WorktreeDiscovery(roots: roots, home: homeDirectory, includeAIRoots: includeAIRoots)
        let roots = scan.roots.map(\.path)
        guard let gitPath else {
            return .init(now: now, threshold: staleDaysThreshold, roots: roots, repositories: [], records: [],
                         onlyReclaimable: onlyReclaimable, warnings: ["Git executable not found."])
        }
        let git = WorktreeGit(runner: runner, executable: gitPath)
        scan.discover(maxDepth: maxDepth)
        var repositories = [WorktreeRepository]()
        var branches = [String: GitDefaultBranch]()
        // Finish registration before scheduling inspections so out-of-root entries participate in deduplication.
        for path in scan.repositoriesByGitDir.values.sorted() {
            let list = await git.run(path, ["worktree", "list", "--porcelain", "-z"])
            if let output = list.text {
                for entry in WorktreeRegistration.parse(output) { scan.register(entry, repo: path) }
            } else {
                scan.warnings.insert("Cannot list registered worktrees: " + path)
            }
            branches[path] = await git.defaultBranch(in: path)
        }
        let duplicates = OrphanWorktreeComparator.compare(Array(scan.candidates.values), warnings: &scan.warnings)
        let activity = processChecker.check(Array(scan.candidates.keys))
        let records = await withTaskGroup(of: WorktreeRecord.self) { group in
            var pending = scan.candidates.values.makeIterator()
            var records = [WorktreeRecord]()
            func submitNext() {
                guard let item = pending.next() else { return }
                let branch = item.repo.flatMap { branches[$0] }
                group.addTask {
                    await git.inspect(item, defaultBranch: branch, now: now, threshold: staleDaysThreshold,
                                      processes: activity[item.path], duplicateAnalysis: duplicates[item.path])
                }
            }
            for _ in 0..<6 { submitNext() }
            for await record in group {
                records.append(record)
                submitNext()
            }
            return records
        }
        let byRepo = Dictionary(grouping: records, by: \.repoPath)
        for (gitDir, path) in scan.repositoriesByGitDir {
            let entries = byRepo[path] ?? []
            let pack = gitDir + "/objects/pack"
            var appleDouble = 0
            if fileInfo(pack) != nil {
                do {
                    appleDouble = try directoryNames(at: pack).filter {
                        $0.hasPrefix("._") && fileInfo(pack + "/" + $0).map { $0.st_mode & S_IFMT } == S_IFREG
                    }.count
                } catch { scan.warnings.insert("Cannot read Git pack directory: " + pack) }
            }
            repositories.append(.init(id: path, name: URL(fileURLWithPath: path).lastPathComponent,
                                      path: path, gitDir: gitDir, defaultBranch: branches[path]?.name,
                                      gitDirBytes: DiskFootprint.bytes(at: gitDir), worktreeCount: entries.count,
                                      linkedWorktreeCount: entries.filter { !$0.isMain }.count,
                                      prunableCount: entries.filter(\.isPrunable).count, appleDoublePackFiles: appleDouble))
        }
        return .init(now: now, threshold: staleDaysThreshold, roots: roots, repositories: repositories,
                     records: records, onlyReclaimable: onlyReclaimable, warnings: Array(scan.warnings))
    }
}

private extension CommandResult {
    var complete: Bool { reason == .exit && !outputMayBeIncomplete && !stdoutTruncated && !stderrTruncated }
    var text: String? {
        guard complete, exitCode == 0 else { return nil }
        return String(data: stdout, encoding: .utf8)
    }
    var line: String? { text?.trimmingCharacters(in: .newlines) }
}

private struct GitDefaultBranch: Sendable {
    let name: String
    let ref: String
}

private struct WorktreeGit: Sendable {
    let runner: any CommandRunning
    let executable: String

    func run(_ path: String, _ args: [String]) async -> CommandResult {
        // Git status otherwise refreshes the index on disk. Ignore inherited GIT_DIR/GIT_WORK_TREE overrides.
        var environment = ProcessInfo.processInfo.environment.filter { ["PATH", "HOME", "XDG_CONFIG_HOME"].contains($0.key) }
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        return await runner.run(executable: executable, arguments: ["-C", path, "-c", "core.fsmonitor=false"] + args,
                                environment: environment)
    }

    func defaultBranch(in repo: String) async -> GitDefaultBranch? {
        if let remote = await run(repo, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).line,
           remote.hasPrefix("origin/") {
            let name = String(remote.dropFirst(7))
            let local = "refs/heads/" + name
            let hasLocal = await run(repo, ["show-ref", "--verify", "--quiet", local]).text != nil
            return .init(name: name, ref: hasLocal ? local : "refs/remotes/" + remote)
        }
        for name in ["main", "master"] {
            let ref = "refs/heads/" + name
            if await run(repo, ["show-ref", "--verify", "--quiet", ref]).text != nil { return .init(name: name, ref: ref) }
        }
        guard let name = await run(repo, ["symbolic-ref", "--short", "HEAD"]).line else { return nil }
        return .init(name: name, ref: "refs/heads/" + name)
    }

    func inspect(_ item: WorktreeCandidate, defaultBranch: GitDefaultBranch?, now: Date, threshold: Int,
                 processes: [String]?, duplicateAnalysis: WorktreeDuplicateAnalysis? = nil) async -> WorktreeRecord {
        let path = item.path
        let reg = item.registration
        let info = fileInfo(path)
        let missing = info == nil && errno == ENOENT
        let type = info.map { $0.st_mode & S_IFMT }
        let symlink = type == S_IFLNK
        let target = symlink ? try? FileManager.default.destinationOfSymbolicLink(atPath: path) : nil
        let targetExists = symlink ? FileManager.default.fileExists(atPath: path) : nil
        let main = path == item.repo
        let prunable = reg?.prunable == true
        let locked = reg?.locked == true
        let directory = type == S_IFDIR
        var content: ContentProtectionScanner?
        var ignoredCount: Int?
        var operation: String?

        var dirtyCount: Int?
        var merged: Bool?
        var unpushed: Bool?
        var upstreamCheckFailed = false
        var lastModified: Date?
        if directory, !prunable, reg?.bare != true,
           let repo = item.repo, let reg,
           main || WorktreeDiscovery.linkedRepository(path + "/.git") == repo {
            let status = await run(path, ["status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching",
                                          "--ignore-submodules=none", "-z"])
            let entries = status.text.flatMap(Self.parseStatus)
            dirtyCount = entries?.dirty
            ignoredCount = entries?.ignored.count
            var scan = ContentProtectionScanner.scan(at: path, worktree: true, ignoredPaths: entries?.ignored,
                                                     untrackedPaths: entries?.untracked ?? [])
            if let gitDir = await run(path, ["rev-parse", "--absolute-git-dir"]).line, !gitDir.isEmpty {
                for marker in ["MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG",
                               "rebase-merge", "rebase-apply"] {
                    if fileInfo(gitDir + "/" + marker) != nil {
                        operation = marker
                        break
                    }
                    if errno != ENOENT { scan.record(.incompleteScan, ".git/" + marker) }
                }
            } else {
                scan.record(.incompleteScan, ".git", reason: "Cannot locate Git operation state")
            }
            content = scan
            if let head = reg.head {
                if let defaultBranch {
                    let ancestor = await run(repo, ["merge-base", "--is-ancestor", head, defaultBranch.ref])
                    if ancestor.complete, ancestor.exitCode == 0 || ancestor.exitCode == 1 { merged = ancestor.exitCode == 0 }
                }
                if let timestamp = await run(repo, ["show", "-s", "--format=%ct", head]).line.flatMap(TimeInterval.init) {
                    let commit = Date(timeIntervalSince1970: timestamp)
                    lastModified = max(scan.newestEntry ?? commit, commit)
                }
            } else {
                lastModified = scan.newestEntry
            }
            if let branch = reg.branch {
                if let count = await run(path, ["rev-list", "--count", "@{u}..HEAD"]).line.flatMap(Int.init) {
                    unpushed = count > 0
                } else {
                    let upstream = await run(path, ["for-each-ref", "--format=%(upstream)", "refs/heads/" + branch])
                    // An existing branch with no configured upstream prints one empty line.
                    upstreamCheckFailed = upstream.text != "\n"
                }
            } else {
                upstreamCheckFailed = true
            }
        }
        let bytes = content?.footprint.physicalBytes ?? (directory && !prunable ? DiskFootprint.bytes(at: path) : 0)
        let days = lastModified.map { max(0, Int(now.timeIntervalSince($0) / 86_400)) }
        var reasons = content?.reasons ?? []
        var safety = SafetyGrade.caution
        var command: String?
        if main || locked || targetExists == true {
            safety = .protected
            if main { reasons.append("Main repository worktree") }
            if locked { reasons.append("Locked by Git") }
            if targetExists == true { reasons.append("Symbolic link points to an existing target") }
        } else if content?.hasProtectedContent == true {
            safety = .protected
        } else if symlink {
            reasons.append("Symbolic link target is missing, inaccessible or unmounted")
        } else if let repo = item.repo, prunable, missing {
            safety = .safe
            reasons.append("Git marks the missing worktree registration as prunable")
            command = "git -C " + shellQuote(repo) + " worktree prune"
        } else if reg == nil {
            reasons.append("Main repository is missing or cannot confirm the worktree registration")
            if let duplicateAnalysis { reasons.append(duplicateAnalysis.reason) }
        } else if !directory || prunable {
            reasons.append("Worktree path or registration is inconsistent and needs inspection")
        } else {
            if let operation { reasons.append("Git operation in progress: " + operation) }
            if let reason = ProcessActivityChecker.reason(processes) { reasons.append(reason) }
            if let dirtyCount {
                reasons.append(dirtyCount == 0 ? "Clean working tree" : "\(dirtyCount) changed or untracked files")
            } else { reasons.append("Cannot read Git status") }
            if let merged, let defaultBranch {
                reasons.append(merged ? "Merged into \(defaultBranch.name)" : "HEAD is not merged into \(defaultBranch.name)")
            } else { reasons.append("Cannot verify merge into the default branch") }
            if unpushed == true { reasons.append("Branch has unpushed commits") }
            if upstreamCheckFailed { reasons.append("Cannot verify upstream commits") }
            if let days {
                reasons.append(days >= threshold ? "Inactive for \(days) days (threshold \(threshold))"
                               : "Active within the last \(threshold) days (\(days) days idle)")
            } else { reasons.append("Cannot determine last activity") }
            if let repo = item.repo, content?.totalCount == 0, operation == nil, processes?.isEmpty == true,
               dirtyCount == 0, merged == true, unpushed != true, !upstreamCheckFailed,
               let days, days >= threshold {
                safety = .safe
                command = "git -C " + shellQuote(repo) + " worktree remove " + shellQuote(path)
            }
        }
        return .init(id: path, path: path, repoPath: item.repo,
                     repoName: item.repo.map { URL(fileURLWithPath: $0).lastPathComponent }, source: item.source,
                     isMain: main, isBare: reg?.bare == true, isLocked: locked, isPrunable: prunable,
                     isSymlink: symlink, symlinkTarget: target, symlinkTargetExists: targetExists,
                     branch: reg?.branch, headCommit: reg?.head, isDetached: reg?.detached == true,
                     isDirty: dirtyCount.map { $0 > 0 }, dirtyFileCount: dirtyCount, isMerged: merged,
                     hasUnpushedCommits: unpushed, sizeBytes: bytes,
                     lastModifiedAt: lastModified.map { SweepPkgJSON.timestamp($0) }, staleDays: days,
                     safety: safety, reasons: reasons, suggestedCommand: command, ignoredEntryCount: ignoredCount,
                     protectedFindings: content?.findings, protectedFindingCount: content?.totalCount,
                     isScanComplete: content?.isComplete, activeGitOperation: operation, activeProcessCount: processes?.count,
                     duplicateAnalysis: duplicateAnalysis)
    }

    // Porcelain -z preserves unusual filenames. Renames and copies have a second, unprefixed path.
    private static func parseStatus(_ text: String) -> (dirty: Int, ignored: [String], untracked: [String])? {
        guard text.isEmpty || text.last == "\0" else { return nil }
        var fields = text.split(separator: "\0").makeIterator()
        var dirty = 0
        var ignored = [String]()
        var untracked = [String]()
        while let field = fields.next() {
            guard field.count > 3, field.dropFirst(2).first == " " else { return nil }
            if field.hasPrefix("!! ") {
                ignored.append(String(field.dropFirst(3)))
            } else {
                dirty += 1
                if field.hasPrefix("?? ") { untracked.append(String(field.dropFirst(3))) }
                if field.prefix(2).contains(where: { $0 == "R" || $0 == "C" }), fields.next() == nil { return nil }
            }
        }
        return (dirty, ignored, untracked)
    }
}
