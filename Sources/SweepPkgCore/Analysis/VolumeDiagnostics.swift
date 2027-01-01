import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

public enum LocalSnapshotStatus: String, Codable, Sendable, Equatable {
    case supported, unsupported, failed
}

public struct LocalSnapshotInfo: Codable, Sendable, Equatable {
    public let name: String
    public let createdAt: String?

    public init(name: String, createdAt: String? = nil) {
        self.name = name
        self.createdAt = createdAt
    }
}

public struct VolumeDiagnostic: Codable, Sendable, Equatable {
    public let mountPoint: String
    public let fileSystemType: String?
    public let isExternal: Bool?
    public let totalBytes: Int64?
    public let availableBytes: Int64?
    public let usedBytes: Int64?
    public let vmVolumeUsedBytes: Int64?
    public let localSnapshotStatus: LocalSnapshotStatus
    public let localSnapshotCount: Int?
    public let oldestSnapshotAt: String?
    public let newestSnapshotAt: String?
    public let snapshots: [LocalSnapshotInfo]?
    public let deletedOpenFileCount: Int?
    public private(set) var warnings: [String]

    public init(mountPoint: String, fileSystemType: String?, isExternal: Bool? = nil,
                totalBytes: Int64? = nil, availableBytes: Int64? = nil, usedBytes: Int64? = nil,
                vmVolumeUsedBytes: Int64? = nil, localSnapshotStatus: LocalSnapshotStatus,
                snapshots: [LocalSnapshotInfo]? = nil, deletedOpenFileCount: Int? = nil, warnings: [String] = []) {
        self.mountPoint = mountPoint
        self.fileSystemType = fileSystemType
        self.isExternal = isExternal
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.usedBytes = usedBytes
        self.vmVolumeUsedBytes = vmVolumeUsedBytes
        self.localSnapshotStatus = localSnapshotStatus
        self.snapshots = snapshots
        localSnapshotCount = snapshots?.count
        let dates = snapshots?.compactMap(\.createdAt)
        oldestSnapshotAt = dates?.min()
        newestSnapshotAt = dates?.max()
        self.deletedOpenFileCount = deletedOpenFileCount
        self.warnings = warnings
        if let snapshotWarning { self.warnings.append(snapshotWarning) }
        if let deletedFileWarning { self.warnings.append(deletedFileWarning) }
    }

    var snapshotWarning: String? {
        guard let count = localSnapshotCount, count > 0 else { return nil }
        return "\(count) APFS local \(count == 1 ? "snapshot" : "snapshots") on \(mountPoint) may delay space recovery"
    }

    var deletedFileWarning: String? {
        guard let count = deletedOpenFileCount, count > 0 else { return nil }
        return "\(count) deleted \(count == 1 ? "file" : "files") still open on \(mountPoint)"
    }
}

public enum ReclaimConfidence: String, Codable, Sendable, Equatable {
    case high, medium, low, unknown
}

public struct SpaceAccounting: Codable, Sendable, Equatable {
    public let footprintBytes: Int64
    public let safeFootprintBytes: Int64
    public let estimatedImmediateReclaimBytes: Int64?
    public let mayBeDelayedBySnapshots: Bool
    public let reclaimConfidence: ReclaimConfidence
    public let confidenceReasons: [String]
    public let privateBytes: Int64?
    public let reclaimableSharedBytes: Int64?
    public let retainedSharedBytes: Int64?
    public let unresolvedBytes: Int64?
}

struct VolumeInspection {
    let diagnostics: [VolumeDiagnostic]
    let mountsByPath: [String: String]
    let safeMounts: Set<String>
    let unresolvedSafePath: Bool

    func accounting(footprintBytes: Int64, safeFootprintBytes: Int64, allocation: SharedSpaceEstimate? = nil,
                    allocationReasons: [String] = [], additionalUnresolvedBytes: Int64 = 0,
                    explicitSelection: Bool = false) -> SpaceAccounting {
        let volumes = safeFootprintBytes == 0 ? diagnostics : diagnostics.filter { safeMounts.contains($0.mountPoint) }
        let snapshots = volumes.compactMap(\.snapshotWarning)
        func result(_ estimate: Int64?, _ confidence: ReclaimConfidence, _ reasons: [String]) -> SpaceAccounting {
            var seen = Set<String>()
            return .init(footprintBytes: footprintBytes, safeFootprintBytes: safeFootprintBytes,
                  estimatedImmediateReclaimBytes: estimate, mayBeDelayedBySnapshots: !snapshots.isEmpty,
                  reclaimConfidence: confidence,
                  confidenceReasons: (reasons + allocationReasons + (allocation?.reasons ?? [])).filter { seen.insert($0).inserted },
                  privateBytes: allocation?.privateBytes,
                  reclaimableSharedBytes: allocation?.reclaimableSharedBytes,
                  retainedSharedBytes: allocation?.retainedSharedBytes,
                  unresolvedBytes: allocation.map { $0.unresolvedBytes + additionalUnresolvedBytes })
        }
        if !explicitSelection && safeFootprintBytes == 0 && (allocation?.footprintBytes ?? 0) == 0 && additionalUnresolvedBytes == 0 && allocationReasons.isEmpty {
            return result(0, .high, ["No allocated bytes selected"] + snapshots)
        }
        if !snapshots.isEmpty { return result(nil, .low, snapshots) }
        var unknown = [String]()
        if unresolvedSafePath || volumes.isEmpty { unknown.append("Cannot resolve the volume for a selected path") }
        for volume in volumes {
            if volume.fileSystemType == nil { unknown.append("Unknown filesystem on \(volume.mountPoint)") }
            if volume.localSnapshotStatus == .failed ||
                (volume.fileSystemType == "apfs" && volume.localSnapshotCount == nil) {
                unknown.append("Cannot verify APFS local snapshots on \(volume.mountPoint)")
            }
            if volume.deletedOpenFileCount == nil { unknown.append("Cannot verify deleted open files on \(volume.mountPoint)") }
        }
        if !unknown.isEmpty { return result(nil, .unknown, unknown) }
        let deleted = volumes.compactMap(\.deletedFileWarning)
        if !deleted.isEmpty { return result(nil, .low, deleted) }
        let warnings = volumes.filter { $0.fileSystemType != "apfs" }.flatMap(\.warnings)
        if !warnings.isEmpty { return result(nil, .unknown, warnings) }
        guard let allocation, allocation.isComplete, allocationReasons.isEmpty,
              additionalUnresolvedBytes == 0 else {
            return result(nil, .unknown, ["File allocation evidence is incomplete for the selected cleanup scope"])
        }
        return result(allocation.privateBytes + allocation.reclaimableSharedBytes, .medium,
                      ["Selected file allocation measured. Concurrent writes can affect net free space"])
    }
}

public struct VolumeDiagnosticsCollector: Sendable {
    // Preserve the path-to-volume mapping: a mount need not be a prefix of a symlink or a macOS firmlink.
    private let probe: @Sendable ([String]) -> [String: VolumeDiagnostic]

    public init(_ probe: @escaping @Sendable ([String]) -> [String: VolumeDiagnostic]) {
        self.probe = probe
    }

    public static let system = Self { paths in SystemVolumes.collect(paths) }

    /// Volume counters only. Never request host-wide files, process metadata or APFS snapshots.
    public static let localMetadata = Self { paths in SystemVolumes.collect(paths, countersOnly: true) }

    public func collect(paths: [String]) -> [VolumeDiagnostic] {
        inspect(paths: paths, safePaths: []).diagnostics
    }

    func inspect(paths: [String], safePaths: [String?]) -> VolumeInspection {
        let targets = Set(paths).union(safePaths.compactMap { $0 }).sorted()
        let resolved = probe(targets)
        var mounts = [String: VolumeDiagnostic]()
        for path in targets {
            if let volume = resolved[path] { mounts[volume.mountPoint] = volume }
        }
        let safe = safePaths.compactMap { path in path.flatMap { resolved[$0]?.mountPoint } }
        return .init(diagnostics: mounts.values.sorted { $0.mountPoint < $1.mountPoint },
                     mountsByPath: resolved.mapValues(\.mountPoint), safeMounts: Set(safe), unresolvedSafePath: safe.count != safePaths.count)
    }
}

enum SnapshotParser {
    static func listing(_ result: CommandResult) -> [LocalSnapshotInfo]? {
        guard result.reason == .exit, result.exitCode == 0, !result.outputMayBeIncomplete,
              !result.stdoutTruncated, !result.stderrTruncated, result.stderr.isEmpty,
              let text = String(data: result.stdout, encoding: .utf8) else { return nil }
        return parse(text)
    }

    // A successful command with an unfamiliar or partial listing is not evidence of zero snapshots.
    static func parse(_ output: String, timeZone: TimeZone = .current) -> [LocalSnapshotInfo]? {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let header = lines.first else { return nil }
        if header.hasPrefix("No snapshots for ") { return [] }
        let names: [String]
        if header.hasPrefix("Snapshots for disk "), header.hasSuffix(":") {
            names = Array(lines.dropFirst())
            guard names.allSatisfy({ $0.hasPrefix("com.apple.") }) else { return nil }
        } else {
            names = lines.compactMap { line in
                let field = line.drop(while: { $0 == "|" || $0.isWhitespace })
                guard field.hasPrefix("Name:") else { return nil }
                return field.dropFirst(5).trimmingCharacters(in: .whitespaces)
            }
            guard !names.isEmpty, !names.contains("") else { return nil }
            if let start = header.lastIndex(of: "("), header.hasSuffix(" found)") {
                guard Int(header[header.index(after: start)...].prefix(while: \.isNumber)) == names.count else { return nil }
            }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return names.map { name in
            let prefix = "com.apple.TimeMachine."
            let stamp = String(name.dropFirst(prefix.count).prefix(17))
            let date = name.hasPrefix(prefix) && stamp.count == 17 ? formatter.date(from: stamp) : nil
            return .init(name: name, createdAt: date.map { SweepPkgJSON.timestamp($0) })
        }
    }
}

private struct MountedVolume {
    let mount: String
    let type: String
    let device: UInt64
    let external: Bool?
    let total: Int64
    let available: Int64
    let used: Int64
    let vmUsed: Int64?
    var sharedUsageMounts: [String] = []
}

private enum SystemVolumes {
    static func collect(_ paths: [String], countersOnly: Bool = false) -> [String: VolumeDiagnostic] {
        guard !paths.isEmpty else { return [:] }
        #if os(Linux)
        let mounts = LinuxMount.table()
        #endif
        var byPath = [String: String]()
        var volumes = [String: MountedVolume]()
        for path in paths {
            guard let target = canonicalPath(path) else { continue }
            #if os(Linux)
            guard let mount = mounts.first(where: { containsPath($0.path, target) }) else { continue }
            byPath[path] = mount.path
            if volumes[mount.path] == nil { volumes[mount.path] = mount.measure(target) }
            #else
            var stats = statfs()
            guard statfs(target, &stats) == 0 else { continue }
            let mount = cString(&stats.f_mntonname)
            byPath[path] = mount
            if volumes[mount] == nil { volumes[mount] = measure(mount, stats: stats, includeVM: !countersOnly) }
            #endif
        }
        guard !volumes.isEmpty else { return [:] }
        let deleted = countersOnly ? nil : deletedFiles()
        let diagnostics = volumes.mapValues { volume in
            var warnings = [String]()
            var status = LocalSnapshotStatus.unsupported
            var snapshots: [LocalSnapshotInfo]?
            #if os(macOS)
            if countersOnly, volume.type == "apfs" {
                status = .failed
                warnings.append("Local metadata mode skips APFS snapshot discovery.")
            } else if volume.type == "apfs" {
                let result = runner.execute("/usr/sbin/diskutil", ["apfs", "listSnapshots", volume.mount], ["LC_ALL": "C"])
                snapshots = SnapshotParser.listing(result)
                status = snapshots == nil ? .failed : .supported
                if status == .failed { warnings.append("Cannot verify APFS local snapshots on \(volume.mount)") }
                for mount in volume.sharedUsageMounts {
                    warnings.append("Cannot read per-volume usage on \(mount). statfs may report shared container usage.")
                }
            }
            #endif
            let count = deleted.map { $0[volume.device]?.count ?? 0 }
            if count == nil { warnings.append("Cannot verify deleted open files on \(volume.mount)") }
            return VolumeDiagnostic(mountPoint: volume.mount, fileSystemType: volume.type, isExternal: volume.external,
                                    totalBytes: volume.total, availableBytes: volume.available, usedBytes: volume.used,
                                    vmVolumeUsedBytes: volume.vmUsed, localSnapshotStatus: status, snapshots: snapshots,
                                    deletedOpenFileCount: count, warnings: warnings)
        }
        return byPath.compactMapValues { diagnostics[$0] }
    }

    #if os(macOS)
    static let runner = ProcessRunner(config: .init(maxOutputSize: 4 * 1024 * 1024, timeout: 5))

    static func cString<T>(_ buffer: inout T) -> String {
        withUnsafePointer(to: &buffer) { String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)) }
    }

    static func measure(_ mount: String, stats: statfs, includeVM: Bool) -> MountedVolume {
        var fs = stats
        let type = cString(&fs.f_fstypename)
        let size = Int64(fs.f_bsize)
        let properties = try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeIsInternalKey])
        var sharedUsageMounts = [String]()
        func usedBytes(_ path: String, _ stats: statfs) -> Int64 {
            if type == "apfs" {
                var attributes = attrlist()
                attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
                attributes.volattr = attrgroup_t(ATTR_VOL_SPACEUSED)
                // getattrlist packs the 64-bit count immediately after the 4-byte length.
                var buffer: (UInt32, UInt32, UInt32) = (0, 0, 0)
                if getattrlist(path, &attributes, &buffer, MemoryLayout.size(ofValue: buffer), 0) == 0 {
                    return withUnsafeBytes(of: buffer) { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
                }
                sharedUsageMounts.append(path)
            }
            return Int64(stats.f_blocks - stats.f_bfree) * Int64(stats.f_bsize)
        }
        let used = usedBytes(mount, fs)
        var vmUsed: Int64?
        if includeVM, type == "apfs", mount == "/" || mount == "/System/Volumes/Data" {
            let vmPath = "/System/Volumes/VM"
            var vm = statfs()
            if statfs(vmPath, &vm) == 0, cString(&vm.f_mntonname) == vmPath {
                vmUsed = usedBytes(vmPath, vm)
            }
        }
        // Match df, excluding space that macOS may be able to purge in the future.
        return .init(mount: mount, type: type, device: UInt64(UInt32(bitPattern: fs.f_fsid.val.0)),
                     external: properties?.volumeIsInternal.map { !$0 }, total: Int64(fs.f_blocks) * size,
                     available: Int64(fs.f_bavail) * size, used: used, vmUsed: vmUsed,
                     sharedUsageMounts: sharedUsageMounts)
    }

    static func deletedFiles() -> [UInt64: Set<UInt64>]? {
        // D and i identify a file even if it has no remaining pathname or several processes hold it.
        let result = runner.execute("/usr/sbin/lsof", ["-nP", "+L1", "-F0pfDti"], ["LC_ALL": "C"])
        guard result.reason == .exit, result.stderr.isEmpty, !result.stdoutTruncated, !result.outputMayBeIncomplete else {
            return nil
        }
        if result.exitCode == 1 && result.stdout.isEmpty { return [:] } // lsof found no matches
        guard result.exitCode == 0 else { return nil }
        return DeletedFileParser.parse(String(decoding: result.stdout, as: UTF8.self))
    }
    #else
    static func deletedFiles() -> [UInt64: Set<UInt64>]? {
        var deleted = [UInt64: Set<UInt64>]()
        let manager = FileManager.default
        do {
            let pids = try directoryNames(at: "/proc")
            guard pids.contains(String(getpid())) else { return nil }
            for pid in pids where Int32(pid) != nil {
                let directory = "/proc/\(pid)/fd"
                do {
                    for fd in try directoryNames(at: directory) {
                        let path = directory + "/" + fd
                        var info = stat()
                        do {
                            guard try manager.destinationOfSymbolicLink(atPath: path).hasSuffix(" (deleted)") else { continue }
                        } catch CocoaError.fileReadNoSuchFile { continue }
                        if stat(path, &info) != 0 {
                            if errno == ENOENT { continue }
                            return nil
                        }
                        if info.st_nlink == 0, info.st_mode & S_IFMT == S_IFREG {
                            deleted[UInt64(info.st_dev), default: []].insert(UInt64(info.st_ino))
                        }
                    }
                } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                    continue // Process exited during enumeration.
                }
            }
        } catch { return nil }
        return deleted
    }
    #endif
}

enum DeletedFileParser {
    static func parse(_ output: String) -> [UInt64: Set<UInt64>]? {
        var deleted = [UInt64: Set<UInt64>]()
        for record in output.split(separator: "\n") where record.first == "f" {
            let fields = record.split(separator: "\0")
            guard fields.contains("tREG") else { continue }
            guard let device = fields.first(where: { $0.hasPrefix("D0x") }).flatMap({ UInt64($0.dropFirst(3), radix: 16) }),
                  let inode = fields.first(where: { $0.first == "i" }).flatMap({ UInt64($0.dropFirst()) }) else { return nil }
            deleted[device, default: []].insert(inode)
        }
        return deleted
    }
}

#if os(Linux)
private struct LinuxMount {
    let path: String
    let type: String
    let device: String

    static func table() -> [Self] {
        guard let text = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line -> Self? in
            let fields = line.split(separator: " ")
            guard let separator = fields.firstIndex(of: "-"), separator >= 6, separator + 1 < fields.count else { return nil }
            let path = String(fields[4]).replacingOccurrences(of: "\\040", with: " ")
                .replacingOccurrences(of: "\\011", with: "\t").replacingOccurrences(of: "\\012", with: "\n")
                .replacingOccurrences(of: "\\134", with: "\\")
            return Self(path: path, type: String(fields[separator + 1]), device: String(fields[2]))
        }.sorted { $0.path.utf8.count > $1.path.utf8.count }
    }

    func measure(_ target: String) -> MountedVolume? {
        var fs = statvfs()
        guard statvfs(target, &fs) == 0, let info = fileInfo(target) else { return nil }
        let size = Int64(fs.f_frsize)
        return .init(mount: path, type: type, device: UInt64(info.st_dev), external: external,
                     total: Int64(fs.f_blocks) * size, available: Int64(fs.f_bavail) * size,
                     used: Int64(fs.f_blocks - fs.f_bfree) * size, vmUsed: nil)
    }

    private var external: Bool? {
        guard let block = canonicalPath("/sys/dev/block/" + device) else { return nil }
        if block.contains("/usb") { return true }
        let disk = fileInfo(block + "/partition") == nil ? block : (block as NSString).deletingLastPathComponent
        guard let flag = try? String(contentsOfFile: disk + "/removable", encoding: .utf8) else { return nil }
        return flag.hasPrefix("1")
    }
}
#endif
