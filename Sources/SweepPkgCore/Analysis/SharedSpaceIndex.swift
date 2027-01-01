import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct SharedSpaceEstimate: Sendable {
    var privateBytes: Int64 = 0
    var reclaimableSharedBytes: Int64 = 0
    var retainedSharedBytes: Int64 = 0
    var unresolvedBytes: Int64 = 0
    var footprintBytes: Int64 = 0
    var reasons = [String]()
    var isComplete = true
    // Scan coverage can be complete while directory metadata remains unsafe to reclaim.
    var hasAllocationGap = false
}

struct SharedSpaceIndex: Sendable {
    private enum Name: Hashable, Sendable {
        case link(UInt64)
        case path(String)
    }

    private struct File: Sendable {
        var evidence: FileAllocationEvidence
        var names: Set<Name>?
        var conflicted = false
        var selectedNamesCount: UInt64 { names.map { UInt64($0.count) } ?? 1 }
        var allNamesSelected: Bool { selectedNamesCount == evidence.linkCount }

        mutating func record(_ observed: FileAllocationEvidence, name: Name?) {
            conflicted = conflicted || !evidence.sameAllocation(as: observed)
            if let name {
                if names == nil { names = [name] }
                else { names!.insert(name) }
            }
        }
    }

    private struct Clone: Hashable {
        let device: UInt64
        let id: UInt64
    }

    // Most entries have one name and no exceptional allocation metadata. Their
    // identity is already the dictionary key, so retain only the remaining data.
    private struct Single: Sendable {
        let allocated: Int64
        let privateBytes: Int64
        let hasCloneID: Bool
        let hasReferenceCount: Bool
        let mayShareBlocks: Bool?
        let sharesAllBlocks: Bool?
        let cloneMappingSupported: Bool
        var conflicted = false

        init?(_ evidence: FileAllocationEvidence) {
            guard evidence.linkCount == 1, evidence.isRegular, evidence.isStable, evidence.reason == nil,
                  let privateBytes = evidence.privateBytes, evidence.sharesAllBlocks != true,
                  evidence.cloneID == nil || evidence.cloneID == evidence.identity.ino,
                  evidence.cloneReferenceCount == nil || evidence.cloneReferenceCount == 1 else { return nil }
            allocated = evidence.allocatedBytes
            self.privateBytes = privateBytes
            hasCloneID = evidence.cloneID != nil
            hasReferenceCount = evidence.cloneReferenceCount != nil
            mayShareBlocks = evidence.mayShareBlocks
            sharesAllBlocks = evidence.sharesAllBlocks
            cloneMappingSupported = evidence.cloneMappingSupported
        }

        mutating func record(_ observed: Self) {
            conflicted = conflicted || allocated != observed.allocated || privateBytes != observed.privateBytes ||
                hasCloneID != observed.hasCloneID || hasReferenceCount != observed.hasReferenceCount ||
                mayShareBlocks != observed.mayShareBlocks || sharesAllBlocks != observed.sharesAllBlocks ||
                cloneMappingSupported != observed.cloneMappingSupported
        }

        func evidence(identity: FileIdentity) -> FileAllocationEvidence {
            return .init(identity: identity, allocatedBytes: allocated, privateBytes: privateBytes, linkCount: 1,
                         linkID: nil, cloneID: hasCloneID ? identity.ino : nil,
                         cloneReferenceCount: hasReferenceCount ? 1 : nil,
                         mayShareBlocks: mayShareBlocks, sharesAllBlocks: sharesAllBlocks,
                         cloneMappingSupported: cloneMappingSupported, isStable: true, reason: nil)
        }
    }

    private var probe = FileAllocationProbe()
    private var files = [FileIdentity: File]()
    private var singles = [FileIdentity: Single]()

    mutating func record(path: String, info: stat) {
        record(path: path, evidence: probe.read(path: path, info: info))
    }

    mutating func record(path: String, evidence: FileAllocationEvidence) {
        if files[evidence.identity] == nil, let single = Single(evidence) {
            if singles[evidence.identity] != nil { singles[evidence.identity]!.record(single) }
            else { singles[evidence.identity] = single }
            return
        }
        if let previous = singles.removeValue(forKey: evidence.identity) {
            files[evidence.identity] = File(evidence: previous.evidence(identity: evidence.identity),
                                            names: nil, conflicted: true)
        }
        // Single-link files need no path storage. Multiple spellings of a hard link
        // are one name when the filesystem supplies a persistent link identity.
        let name: Name? = evidence.linkCount == 1 || !evidence.isRegular ? nil :
            evidence.linkID.map(Name.link) ?? .path(entryPath(path))
        if files[evidence.identity] != nil {
            files[evidence.identity]!.record(evidence, name: name)
        } else {
            files[evidence.identity] = File(evidence: evidence, names: name.map { [$0] })
        }
    }

    func estimate() -> SharedSpaceEstimate {
        var result = SharedSpaceEstimate()
        var reasons = Set<String>()
        var clones = [Clone: [File]]()
        func unresolved(_ bytes: Int64, _ reason: String, scanGap: Bool = true) {
            result.unresolvedBytes += bytes
            result.isComplete = false
            result.hasAllocationGap = result.hasAllocationGap || scanGap
            reasons.insert(reason)
        }
        for single in singles.values {
            result.footprintBytes += single.allocated
            if single.conflicted {
                unresolved(single.allocated, "File allocation or link references changed between observations")
            } else {
                result.privateBytes += single.privateBytes
                if single.privateBytes < single.allocated {
                    unresolved(single.allocated - single.privateBytes,
                               "Partially shared or snapshot-retained allocation cannot be resolved from file attributes")
                }
            }
        }
        for file in files.values {
            let evidence = file.evidence
            result.footprintBytes += evidence.allocatedBytes
            guard evidence.allocatedBytes > 0 else {
                if file.conflicted || (evidence.isRegular && !evidence.isStable) {
                    unresolved(0, "File allocation changed between observations")
                }
                continue
            }
            if file.conflicted || evidence.linkCount == 0 || file.selectedNamesCount > evidence.linkCount {
                unresolved(evidence.allocatedBytes, "File allocation or link references changed between observations")
                continue
            }
            if !evidence.isRegular {
                unresolved(evidence.allocatedBytes, evidence.reason ?? "Non-file allocation has no verified private-byte measurement",
                           scanGap: !evidence.isDirectory)
                continue
            }
            guard evidence.isStable else {
                unresolved(evidence.allocatedBytes, evidence.reason ?? "File allocation could not be checked")
                continue
            }
            if evidence.sharesAllBlocks == true &&
                (evidence.cloneID == nil || evidence.cloneReferenceCount.map { $0 < 2 } == true ||
                 evidence.privateBytes.map { $0 > 0 } == true) {
                unresolved(evidence.allocatedBytes, "Full-clone attributes are missing or contradict private allocation")
                continue
            }
            if evidence.sharesAllBlocks == true, let id = evidence.cloneID {
                clones[Clone(device: evidence.identity.dev, id: id), default: []].append(file)
                continue
            }
            if !file.allNamesSelected {
                result.retainedSharedBytes += evidence.allocatedBytes
                continue
            }
            guard let privateBytes = evidence.privateBytes else {
                // A stable Linux stat measurement covers occupancy even when the platform cannot measure private allocation.
                unresolved(evidence.allocatedBytes, evidence.reason ?? "Private file allocation is unknown",
                           scanGap: !evidence.privateAllocationUnsupported)
                continue
            }
            result.privateBytes += privateBytes
            if privateBytes < evidence.allocatedBytes {
                unresolved(evidence.allocatedBytes - privateBytes,
                           "Partially shared or snapshot-retained allocation cannot be resolved from file attributes")
            }
        }
        for group in clones.values {
            let first = group[0].evidence
            let allocated = group.map { $0.evidence.allocatedBytes }.max()!
            let references = Set(group.compactMap { $0.evidence.cloneReferenceCount })
            guard references.count == 1, let count = references.first, count > 0,
                  group.allSatisfy({ $0.evidence.cloneReferenceCount != nil }),
                  group.allSatisfy({ $0.evidence.allocatedBytes == first.allocatedBytes }),
                  group.count <= Int(count) else {
                unresolved(allocated, "Full-clone allocation or reference counts are inconsistent")
                continue
            }
            if group.contains(where: { !$0.allNamesSelected }) || group.count < Int(count) {
                result.retainedSharedBytes += allocated
                continue
            }
            guard group.allSatisfy({ $0.evidence.cloneMappingSupported && $0.evidence.privateBytes == 0 }) else {
                unresolved(allocated, "Complete clone mapping is unavailable or private allocation differs")
                continue
            }
            result.reclaimableSharedBytes += allocated
            // CLONE_REFCNT only describes full clones. A modified clone outside
            // this group can retain some extents even when every full clone goes.
            unresolved(0, "Full-clone group assumes no retained partial clones or snapshots; file attributes cannot prove this")
        }
        result.reasons = reasons.sorted()
        return result
    }
}
