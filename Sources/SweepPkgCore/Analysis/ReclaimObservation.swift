import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Compare two independently requested previews. No saved paths are read or executed.
public enum ReclaimPlanChange: String, Sendable {
    case unchanged, changed, incomplete
}

public extension ResourceReport where Document == ReclaimPlanDocument {
    func change(since earlier: Self) -> ReclaimPlanChange {
        guard coverage == .complete, earlier.coverage == .complete,
              let current = document.observationID, let previous = earlier.document.observationID
        else { return .incomplete }
        return current == previous ? .unchanged : .changed
    }
}

/// A change indicator for an observed scope, never an authorization or a content digest.
/// Reuse the planner's sorted, verified entries. No additional file reads or saved scan manifests.
enum ReclaimObservation {
    private struct Header: Encodable {
        let scope: ReclaimPlanScope
        let plans: [ReclaimPlan]
        let protectedCount: Int
        let entryCount: Int
    }

    static func id(scope: ReclaimPlanScope, plans: [ReclaimPlan], protections: [(String, stat)],
                   entries: [ProjectSpaceEntry]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let header = try encoder.encode(Header(scope: scope, plans: plans, protectedCount: protections.count, entryCount: entries.count))
        var includeHeader = true
        var index = 0
        let digest = try SHA256Hasher.hash {
            try Task.checkCancellation()
            if includeHeader {
                includeHeader = false
                return header
            }
            guard index < protections.count + entries.count else { return nil }
            var chunk = Data()
            chunk.reserveCapacity(64 * 1024)
            while chunk.count < 64 * 1024 && index < protections.count + entries.count {
                if index < protections.count {
                    let (path, info) = protections[index]
                    append(path, info, to: &chunk)
                } else {
                    let entry = entries[index - protections.count]
                    append(entry.path, entry.info, to: &chunk)
                }
                index += 1
            }
            return chunk
        }
        return "observation:1:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func append(_ path: String, _ info: stat, to data: inout Data) {
        #if os(Linux)
        let m = info.st_mtim, c = info.st_ctim
        #else
        let m = info.st_mtimespec, c = info.st_ctimespec
        #endif
        // A length-prefixed path permits arbitrary separators. Access time can change during a read.
        let row = "\(path.utf8.count):\(path):\(info.st_dev):\(info.st_ino):\(info.st_mode):\(info.st_size):"
            + "\(info.st_blocks):\(info.st_nlink):\(m.tv_sec):\(m.tv_nsec):\(c.tv_sec):\(c.tv_nsec)\n"
        data.append(contentsOf: row.utf8)
    }
}
