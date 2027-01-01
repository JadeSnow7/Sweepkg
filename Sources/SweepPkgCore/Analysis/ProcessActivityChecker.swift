import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public struct ProcessActivityChecker: Sendable {
    // One snapshot per analysis. A missing snapshot is unknown, an empty one confirms no matches.
    private let snapshot: @Sendable ([String]) -> [String: [String]]?

    public init(_ snapshot: @escaping @Sendable ([String]) -> [String: [String]]?) {
        self.snapshot = snapshot
    }

    func check(_ paths: [String]) -> [String: [String]] {
        guard !paths.isEmpty, let matches = snapshot(paths) else { return [:] }
        return Dictionary(uniqueKeysWithValues: paths.map { ($0, matches[$0, default: []].sorted()) })
    }

    public static let system = Self { paths in
        var matches = [String: Set<String>]()
        func record(_ file: String, process: String) {
            guard file.hasPrefix("/") else { return }
            for path in paths where containsPath(path, file) {
                matches[path, default: []].insert(process)
            }
        }
        #if os(Linux)
        // Minimal Linux distributions often have procfs but no lsof.
        do {
            let processes = try directoryNames(at: "/proc")
            guard processes.contains(String(getpid())) else { return nil }
            for pid in processes where Int32(pid) != nil {
                let base = "/proc/" + pid
                do {
                    let name = try String(contentsOfFile: base + "/comm", encoding: .utf8).trimmingCharacters(in: .newlines)
                    let descriptors = try directoryNames(at: base + "/fd")
                    for item in ["cwd", "exe"] + descriptors.map({ "fd/" + $0 }) {
                        do {
                            let file = try FileManager.default.destinationOfSymbolicLink(atPath: base + "/" + item)
                            record(file, process: "\(name) (\(pid))")
                        } catch CocoaError.fileReadNoSuchFile { continue }
                    }
                } catch {
                    // A process can exit while its file descriptors are being enumerated.
                    if fileInfo(base) == nil && errno == ENOENT { continue }
                    return nil
                }
            }
        } catch { return nil }
        #else
        // In the C locale lsof escapes UTF-8 path bytes, preventing matches on non-ASCII directories.
        let result = ProcessRunner().execute("/usr/sbin/lsof", ["-nP", "-F0pcfn"], ["LC_ALL": "en_US.UTF-8"])
        guard result.reason == .exit, result.exitCode == 0, !result.stdoutTruncated, !result.outputMayBeIncomplete,
              result.stderr.isEmpty, let output = String(data: result.stdout, encoding: .utf8) else { return nil }
        var pid = ""
        var name = ""
        let currentPID = String(getpid())
        var sawOwnPath = false
        for field in output.split(separator: "\0") {
            let value = field.drop(while: { $0 == "\n" })
            switch value.first {
            case "p": pid = String(value.dropFirst())
            case "c": name = String(value.dropFirst())
            case "n" where value.hasPrefix("n/"):
                guard !pid.isEmpty, !name.isEmpty else { return nil }
                if pid == currentPID { sawOwnPath = true }
                record(String(value.dropFirst()), process: "\(name) (\(pid))")
            default: break
            }
        }
        guard sawOwnPath else { return nil }
        #endif
        return matches.mapValues { Array($0) }
    }

    static func reason(_ processes: [String]?) -> String? {
        guard let processes else { return "Cannot verify active processes or open files" }
        guard !processes.isEmpty else { return nil }
        return "In use by active process (" + processes.prefix(3).joined(separator: ", ") + ")"
    }
}
