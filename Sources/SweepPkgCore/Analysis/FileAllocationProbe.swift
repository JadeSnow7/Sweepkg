import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct FileAllocationEvidence: Sendable, Equatable {
    let identity: FileIdentity
    let allocatedBytes: Int64
    let privateBytes: Int64?
    let linkCount: UInt64
    let linkID: UInt64?
    let cloneID: UInt64?
    let cloneReferenceCount: UInt32?
    let mayShareBlocks: Bool?
    let sharesAllBlocks: Bool?
    let cloneMappingSupported: Bool
    let isStable: Bool
    let reason: String?
    var isRegular = true
    var isDirectory = false
    var privateAllocationUnsupported = false

    func sameAllocation(as other: Self) -> Bool {
        identity == other.identity && allocatedBytes == other.allocatedBytes && privateBytes == other.privateBytes &&
        linkCount == other.linkCount && cloneID == other.cloneID && cloneReferenceCount == other.cloneReferenceCount &&
        mayShareBlocks == other.mayShareBlocks && sharesAllBlocks == other.sharesAllBlocks &&
        cloneMappingSupported == other.cloneMappingSupported && isStable == other.isStable && reason == other.reason &&
        isRegular == other.isRegular && isDirectory == other.isDirectory &&
        privateAllocationUnsupported == other.privateAllocationUnsupported
    }
}

struct FileAllocationProbe: Sendable {
    #if os(macOS)
    private struct Volume: Sendable {
        let apfs: Bool
        let cloneMapping: Bool
    }
    private var volumes = [UInt64: Volume]()
    #endif

    mutating func read(path: String, info: stat) -> FileAllocationEvidence {
        read(location: .path(path), info: info)
    }

    mutating func read(directoryFD: Int32, name: String, info: stat) -> FileAllocationEvidence {
        read(location: .entry(directoryFD, name), info: info)
    }

    private enum Location {
        case path(String)
        case entry(Int32, String)

        var valid: Bool {
            switch self {
            case .path(let path): return !path.utf8.contains(0)
            case .entry(_, let name): return !name.isEmpty && !name.utf8.contains(0) && !name.contains("/")
            }
        }

        func info() -> stat? {
            switch self {
            case .path(let path): return fileInfo(path)
            case .entry(let fd, let name):
                var info = stat()
                return fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 ? info : nil
            }
        }

        #if os(macOS)
        func attributes(_ request: UnsafeMutablePointer<attrlist>, _ buffer: UnsafeMutableRawPointer?, _ count: Int, _ options: UInt32) -> Int32 {
            switch self {
            case .path(let path): return getattrlist(path, request, buffer, count, options)
            case .entry(let fd, let name): return getattrlistat(fd, name, request, buffer, count, UInt(options))
            }
        }
        #endif
    }

    private mutating func read(location: Location, info: stat) -> FileAllocationEvidence {
        let identity = FileIdentity(info)
        let allocated = Int64(info.st_blocks) * 512
        func unavailable(_ reason: String, stable: Bool = false, unsupported: Bool = false) -> FileAllocationEvidence {
            .init(identity: identity, allocatedBytes: allocated, privateBytes: allocated == 0 ? 0 : nil,
                  linkCount: UInt64(info.st_nlink), linkID: nil, cloneID: nil, cloneReferenceCount: nil,
                  mayShareBlocks: nil, sharesAllBlocks: nil, cloneMappingSupported: false,
                  isStable: stable, reason: reason, isRegular: info.st_mode & S_IFMT == S_IFREG,
                  isDirectory: info.st_mode & S_IFMT == S_IFDIR, privateAllocationUnsupported: unsupported)
        }
        guard location.valid else { return unavailable("Invalid allocation path") }
        guard info.st_mode & S_IFMT == S_IFREG else {
            return unavailable(info.st_mode & S_IFMT == S_IFDIR ?
                "Directory metadata has no verified private-byte measurement" :
                "Non-regular file allocation has no verified private-byte measurement")
        }
        #if os(macOS)
        let volume: Volume
        if let known = volumes[identity.dev] {
            volume = known
        } else {
            let measured = Self.volume(location)
            volumes[identity.dev] = measured
            volume = measured
        }
        guard volume.apfs else {
            return unavailable("Private allocation is unavailable on this filesystem",
                               stable: location.info().map { Self.unchanged(info, $0) } == true)
        }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_FILEID)
        request.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE | ATTR_CMNEXT_LINKID | ATTR_CMNEXT_CLONEID |
                                      ATTR_CMNEXT_EXT_FLAGS | ATTR_CMNEXT_CLONE_REFCNT)
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 128) { bytes in
            bytes.initialize(repeating: 0)
            let result = location.attributes(&request, bytes.baseAddress!, bytes.count,
                                             UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED))
            guard result == 0 else { return unavailable("Cannot read file allocation attributes") }
            let raw = UnsafeRawBufferPointer(bytes)
            var cursor = AllocationAttributeCursor(raw)
            guard let length: UInt32 = cursor.read(), length >= 24, length <= raw.count,
                  let returned: attribute_set_t = cursor.read(),
                  returned.commonattr == request.commonattr,
                  returned.volattr == 0, returned.dirattr == 0,
                  returned.fileattr & ~request.fileattr == 0,
                  returned.forkattr & ~request.forkattr == 0,
                  let ino: UInt64 = cursor.read() else { return unavailable("Incomplete file allocation attributes") }
            let links: UInt32? = returned.fileattr & attrgroup_t(ATTR_FILE_LINKCOUNT) != 0 ? cursor.read() : nil
            let size: Int64? = returned.fileattr & attrgroup_t(ATTR_FILE_ALLOCSIZE) != 0 ? cursor.read() : nil
            let privateBytes: Int64? = returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 ? cursor.read() : nil
            let linkID: UInt64? = returned.forkattr & attrgroup_t(ATTR_CMNEXT_LINKID) != 0 ? cursor.read() : nil
            let clone: UInt64? = returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONEID) != 0 ? cursor.read() : nil
            let flags: UInt64? = returned.forkattr & attrgroup_t(ATTR_CMNEXT_EXT_FLAGS) != 0 ? cursor.read() : nil
            let references: UInt32? = returned.forkattr & attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT) != 0 ? cursor.read() : nil
            guard cursor.offset == Int(length), ino == identity.ino, let links, links == info.st_nlink,
                  let size, size >= 0, size == allocated,
                  privateBytes.map({ $0 >= 0 && $0 <= size }) ?? true,
                  let after = location.info(), Self.unchanged(info, after) else {
                return unavailable("File allocation changed during measurement or returned inconsistent attributes")
            }
            return .init(identity: identity, allocatedBytes: size, privateBytes: privateBytes,
                         linkCount: UInt64(links), linkID: linkID, cloneID: clone.flatMap { $0 == 0 ? nil : $0 },
                         cloneReferenceCount: references,
                         mayShareBlocks: flags.map { $0 & UInt64(EF_MAY_SHARE_BLOCKS | EF_SHARES_ALL_BLOCKS) != 0 },
                         sharesAllBlocks: flags.map { $0 & UInt64(EF_SHARES_ALL_BLOCKS) != 0 },
                         cloneMappingSupported: volume.cloneMapping, isStable: true,
                         reason: privateBytes == nil ? "Private allocation attribute was not returned" : nil)
        }
        #else
        return unavailable("Private allocation and copy-on-write sharing are not verified on this filesystem",
                           stable: location.info().map { Self.unchanged(info, $0) } == true, unsupported: true)
        #endif
    }

    private static func unchanged(_ before: stat, _ after: stat) -> Bool {
        guard FileIdentity(before) == FileIdentity(after), before.st_mode == after.st_mode,
              before.st_size == after.st_size, before.st_blocks == after.st_blocks,
              before.st_nlink == after.st_nlink else { return false }
        #if os(macOS)
        return before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec && before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec &&
            before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec && before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec
        #else
        return before.st_mtim.tv_sec == after.st_mtim.tv_sec && before.st_mtim.tv_nsec == after.st_mtim.tv_nsec &&
            before.st_ctim.tv_sec == after.st_ctim.tv_sec && before.st_ctim.tv_nsec == after.st_ctim.tv_nsec
        #endif
    }

    #if os(macOS)
    private static func volume(_ location: Location) -> Volume {
        var fs = statfs()
        let status: Int32
        switch location {
        case .path(let path): status = statfs(path, &fs)
        case .entry(let fd, _): status = fstatfs(fd, &fs)
        }
        guard status == 0 else { return .init(apfs: false, cloneMapping: false) }
        let apfs = withUnsafePointer(to: &fs.f_fstypename) {
            String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self)) == "apfs"
        }
        guard apfs else { return .init(apfs: false, cloneMapping: false) }
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_CAPABILITIES)
        let mapping = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 80) { bytes -> Bool in
            bytes.initialize(repeating: 0)
            let status: Int32
            switch location {
            case .path(let path): status = getattrlist(path, &request, bytes.baseAddress!, bytes.count, 0)
            case .entry(let fd, _): status = fgetattrlist(fd, &request, bytes.baseAddress!, bytes.count, 0)
            }
            guard status == 0 else { return false }
            let raw = UnsafeRawBufferPointer(bytes)
            var cursor = AllocationAttributeCursor(raw)
            guard let length: UInt32 = cursor.read(), length == 56,
                  let returned: attribute_set_t = cursor.read(),
                  returned.commonattr == attrgroup_t(ATTR_CMN_RETURNED_ATTRS),
                  returned.volattr == attrgroup_t(ATTR_VOL_CAPABILITIES),
                  returned.dirattr == 0, returned.fileattr == 0, returned.forkattr == 0,
                  let capabilities: vol_capabilities_attr_t = cursor.read() else { return false }
            let mask = UInt32(VOL_CAP_FMT_CLONE_MAPPING)
            return capabilities.valid.0 & mask != 0 && capabilities.capabilities.0 & mask != 0
        }
        return .init(apfs: true, cloneMapping: mapping)
    }
    #endif
}

#if os(macOS)
private struct AllocationAttributeCursor {
    let bytes: UnsafeRawBufferPointer
    var offset = 0

    init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

    mutating func read<T>() -> T? {
        guard offset + MemoryLayout<T>.size <= bytes.count else { return nil }
        defer { offset += MemoryLayout<T>.size }
        return bytes.loadUnaligned(fromByteOffset: offset, as: T.self)
    }
}
#endif
