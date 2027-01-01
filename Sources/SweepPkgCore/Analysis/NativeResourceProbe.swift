import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

enum NativeResourceProbe {
    enum ProbeError: Error { case unreadable }

    static func gap(_ code: String, _ pid: Int32, _ reason: String) -> ResourceReportGap {
        .init(code: code, subject: String(pid), reason: reason)
    }

    static func identityFailureCode() -> String {
        switch errno {
        case ESRCH, ENOENT: return "process_exited"
        case EACCES, EPERM: return "process_access_denied"
        default: return "process_identity_unavailable"
        }
    }

    // Divide before multiplying so cumulative kernel counters cannot overflow a temporary product.
    static func nanoseconds(_ ticks: UInt64, numerator: UInt32, denominator: UInt32) -> UInt64? {
        guard denominator > 0 else { return nil }
        let denominator = UInt64(denominator)
        let whole = (ticks / denominator).multipliedReportingOverflow(by: UInt64(numerator))
        guard !whole.overflow else { return nil }
        let fraction = (ticks % denominator) * UInt64(numerator) / denominator
        let sum = whole.partialValue.addingReportingOverflow(fraction)
        return sum.overflow ? nil : sum.partialValue
    }

    #if os(macOS)
    static func pids() throws -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { throw ProbeError.unreadable }
        var values = [Int32](repeating: 0, count: Int(count) + 256)
        let capacity = values.count * MemoryLayout<Int32>.stride
        let actual = values.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard actual > 0, Int(actual) < capacity / MemoryLayout<Int32>.stride else { throw ProbeError.unreadable }
        return values.prefix(Int(actual)).filter { $0 > 0 }.sorted()
    }

    static func identity(_ pid: Int32) -> String? {
        var info = proc_bsdinfo()
        let size = MemoryLayout.size(ofValue: info)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size)) == size else { return nil }
        // Keep full microsecond precision: identity must not collapse two short-lived starts.
        let base = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(info.pbi_start_tvsec)))
        return String(base.dropLast()) + String(format: ".%06lluZ", info.pbi_start_tvusec)
    }

    static func read(_ pid: Int32, includeMetrics: Bool, includePaths: Bool) -> NativeProcessObservation {
        var result = NativeProcessObservation()
        if includeMetrics {
            var task = proc_taskinfo()
            let taskSize = MemoryLayout.size(ofValue: task)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(taskSize)) == taskSize {
                result.rss = task.pti_resident_size
            } else { result.gaps.append(gap("rss_unavailable", pid, "Resident memory could not be read.")) }
            var usage = rusage_info_v2()
            let usageStatus = withUnsafeMutablePointer(to: &usage) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            }
            if usageStatus == 0 {
                var timebase = mach_timebase_info_data_t()
                let total = usage.ri_user_time.addingReportingOverflow(usage.ri_system_time)
                if !total.overflow, mach_timebase_info(&timebase) == KERN_SUCCESS {
                    result.cpu = nanoseconds(total.partialValue, numerator: timebase.numer, denominator: timebase.denom)
                }
                if result.cpu == nil { result.gaps.append(gap("cpu_unavailable", pid, "Kernel CPU time could not be converted to nanoseconds.")) }
                result.read = usage.ri_diskio_bytesread
                result.written = usage.ri_diskio_byteswritten
            } else {
                for code in ["cpu_unavailable", "read_bytes_unavailable", "written_bytes_unavailable"] {
                    result.gaps.append(gap(code, pid, "The process resource counter could not be read."))
                }
            }
        }
        if includePaths {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0 { result.executable = cString(path) }
            else { result.gaps.append(gap("executable_unavailable", pid, "Executable path could not be read.")) }
            var vnode = proc_vnodepathinfo()
            let vnodeSize = MemoryLayout.size(ofValue: vnode)
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vnode, Int32(vnodeSize)) == vnodeSize {
                result.cwd = withUnsafeBytes(of: vnode.pvi_cdir.vip_path) { bytes in cString(bytes.map { CChar(bitPattern: $0) }) }
            } else { result.gaps.append(gap("cwd_unavailable", pid, "Working directory could not be read.")) }
            do { result.arguments = try arguments(pid) }
            catch { result.gaps.append(gap("startup_paths_unavailable", pid, "Startup path clues could not be read without environment data.")) }
        }
        errno = 0
        let required = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        if required < 0 || (required == 0 && errno != 0) {
            result.gaps.append(gap("open_files_unavailable", pid, "File descriptors could not be enumerated."))
            return result
        }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(required) / MemoryLayout<proc_fdinfo>.stride + 32)
        errno = 0
        let count = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
        guard count >= 0, count != 0 || errno == 0, Int(count) < descriptors.count * MemoryLayout<proc_fdinfo>.stride else {
            result.gaps.append(gap("open_files_unavailable", pid, "The descriptor list was unreadable or changed during enumeration."))
            return result
        }
        for descriptor in descriptors.prefix(Int(count) / MemoryLayout<proc_fdinfo>.stride) {
            if descriptor.proc_fdtype == PROX_FDTYPE_VNODE && includePaths {
                var file = vnode_fdinfowithpath()
                let size = MemoryLayout.size(ofValue: file)
                if proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &file, Int32(size)) == size {
                    result.files.append(withUnsafeBytes(of: file.pvip.vip_path) { bytes in cString(bytes.map { CChar(bitPattern: $0) }) })
                } else { result.gaps.append(gap("open_file_unavailable", pid, "A file descriptor closed or could not be read.")) }
            } else if descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
                var socket = socket_fdinfo()
                let size = MemoryLayout.size(ofValue: socket)
                guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &socket, Int32(size)) == size else {
                    result.gaps.append(gap("socket_unavailable", pid, "A socket closed or could not be read."))
                    continue
                }
                let info = socket.psi
                guard info.soi_family == AF_INET || info.soi_family == AF_INET6 else { continue }
                let tcp = info.soi_protocol == IPPROTO_TCP && info.soi_kind == SOCKINFO_TCP
                let udp = info.soi_protocol == IPPROTO_UDP && info.soi_kind == SOCKINFO_IN
                guard udp || (tcp && info.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN) else { continue }
                let ip = tcp ? info.soi_proto.pri_tcp.tcpsi_ini : info.soi_proto.pri_in
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: ip.insi_lport)))
                guard port > 0 else { continue }
                var address = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                if ip.insi_vflag & UInt8(INI_IPV4) != 0 {
                    var value = ip.insi_laddr.ina_46.i46a_addr4
                    guard inet_ntop(AF_INET, &value, &address, socklen_t(address.count)) != nil else { continue }
                } else {
                    var value = ip.insi_laddr.ina_6
                    guard inet_ntop(AF_INET6, &value, &address, socklen_t(address.count)) != nil else { continue }
                }
                result.bindings.append(.init(pid: pid, protocol: tcp ? "tcp" : "udp", address: cString(address), port: port, state: tcp ? "listening" : "bound"))
            }
        }
        return result
    }

    private static func cString(_ bytes: [CChar]) -> String {
        String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func arguments(_ pid: Int32) throws -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size >= 4, size <= 16 * 1024 * 1024 else { throw ProbeError.unreadable }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { throw ProbeError.unreadable }
        bytes = Array(bytes.prefix(size))
        let argc = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0, argc <= bytes.count else { throw ProbeError.unreadable }
        var offset = MemoryLayout<Int32>.size
        guard let end = bytes[offset...].firstIndex(of: 0) else { throw ProbeError.unreadable }
        offset = end + 1
        while offset < bytes.count && bytes[offset] == 0 { offset += 1 }
        var values = [String]()
        for _ in 0..<argc {
            guard offset < bytes.count, let end = bytes[offset...].firstIndex(of: 0) else { throw ProbeError.unreadable }
            values.append(String(decoding: bytes[offset..<end], as: UTF8.self))
            offset = end + 1
        }
        // Do not parse the trailing environment region.
        return values
    }
    #else
    static func pids() throws -> [Int32] {
        try FileManager.default.contentsOfDirectory(atPath: "/proc").compactMap(Int32.init).filter { $0 > 0 }.sorted()
    }

    private static func statFields(_ pid: Int32) throws -> [Substring] {
        let text = try String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8)
        guard let end = text.lastIndex(of: ")") else { throw ProbeError.unreadable }
        let fields = text[text.index(after: end)...].split(whereSeparator: \.isWhitespace)
        guard fields.count >= 22 else { throw ProbeError.unreadable }
        return fields
    }

    static func identity(_ pid: Int32) -> String? {
        do {
            let fields = try statFields(pid)
            let ticks = sysconf(Int32(_SC_CLK_TCK))
            guard let start = UInt64(fields[19]), ticks > 0 else { return nil }
            let stat = try String(contentsOfFile: "/proc/stat", encoding: .utf8)
            guard let value = stat.split(separator: "\n").first(where: { $0.hasPrefix("btime ") })?.split(separator: " ").last,
                  let boot = UInt64(value) else { return nil }
            let seconds = boot.addingReportingOverflow(start / UInt64(ticks))
            guard !seconds.overflow else { return nil }
            let nanos = (start % UInt64(ticks)).multipliedReportingOverflow(by: 1_000_000_000)
            guard !nanos.overflow else { return nil }
            let base = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: Double(seconds.partialValue)))
            return String(base.dropLast()) + String(format: ".%09lluZ", nanos.partialValue / UInt64(ticks))
        } catch { return nil }
    }

    static func read(_ pid: Int32, includeMetrics: Bool, includePaths: Bool) -> NativeProcessObservation {
        let base = "/proc/\(pid)"
        var result = NativeProcessObservation()
        if includeMetrics {
            do {
                let fields = try statFields(pid)
                let ticks = sysconf(Int32(_SC_CLK_TCK))
                if let user = UInt64(fields[11]), let system = UInt64(fields[12]), ticks > 0, ticks <= UInt32.max {
                    let total = user.addingReportingOverflow(system)
                    if !total.overflow { result.cpu = nanoseconds(total.partialValue, numerator: 1_000_000_000, denominator: UInt32(ticks)) }
                }
                let pageSize = sysconf(Int32(_SC_PAGESIZE))
                if let pages = UInt64(fields[21]), pageSize > 0 {
                    let bytes = pages.multipliedReportingOverflow(by: UInt64(pageSize))
                    if !bytes.overflow { result.rss = bytes.partialValue }
                }
            } catch { result.gaps.append(gap("process_stat_unavailable", pid, "The process statistics file could not be read.")) }
            if result.cpu == nil { result.gaps.append(gap("cpu_unavailable", pid, "CPU time could not be read.")) }
            if result.rss == nil { result.gaps.append(gap("rss_unavailable", pid, "Resident memory could not be read.")) }
            do {
                let lines = try String(contentsOfFile: base + "/io", encoding: .utf8)
                for line in lines.split(separator: "\n") {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    guard fields.count == 2 else { continue }
                    if fields[0] == "read_bytes:" { result.read = UInt64(fields[1]) }
                    if fields[0] == "write_bytes:" { result.written = UInt64(fields[1]) }
                }
            } catch { result.gaps.append(gap("process_io_unavailable", pid, "The process I/O file could not be read.")) }
            if result.read == nil { result.gaps.append(gap("read_bytes_unavailable", pid, "Read byte counter could not be read.")) }
            if result.written == nil { result.gaps.append(gap("written_bytes_unavailable", pid, "Write byte counter could not be read.")) }
        }
        if includePaths {
            do { result.cwd = try FileManager.default.destinationOfSymbolicLink(atPath: base + "/cwd") }
            catch { result.gaps.append(gap("cwd_unavailable", pid, "Working directory could not be read.")) }
            do { result.executable = try FileManager.default.destinationOfSymbolicLink(atPath: base + "/exe") }
            catch { result.gaps.append(gap("executable_unavailable", pid, "Executable path could not be read.")) }
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: base + "/cmdline"))
                result.arguments = data.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
            } catch { result.gaps.append(gap("startup_paths_unavailable", pid, "Startup path clues could not be read.")) }
        }
        var sockets = Set<String>()
        do {
            for fd in try FileManager.default.contentsOfDirectory(atPath: base + "/fd").sorted() {
                do {
                    let path = try FileManager.default.destinationOfSymbolicLink(atPath: base + "/fd/" + fd)
                    if path.hasPrefix("socket:["), path.hasSuffix("]") { sockets.insert(String(path.dropFirst(8).dropLast())) }
                    else if includePaths && path.hasPrefix("/") { result.files.append(path) }
                } catch { result.gaps.append(gap("open_file_unavailable", pid, "A file descriptor closed or could not be read.")) }
            }
        } catch { result.gaps.append(gap("open_files_unavailable", pid, "File descriptors could not be enumerated.")) }
        guard !sockets.isEmpty else { return result }
        for name in ["tcp", "tcp6", "udp", "udp6"] {
            do {
                let text = try String(contentsOfFile: base + "/net/" + name, encoding: .utf8)
                for line in text.split(separator: "\n").dropFirst() {
                    let fields = line.split(whereSeparator: \.isWhitespace)
                    guard fields.count > 9, sockets.contains(String(fields[9])), name.hasPrefix("udp") || fields[3] == "0A" else { continue }
                    let local = fields[1].split(separator: ":")
                    guard local.count == 2, let port = Int(local[1], radix: 16), port > 0,
                          let address = linuxAddress(String(local[0])) else { continue }
                    let tcp = name.hasPrefix("tcp")
                    result.bindings.append(.init(pid: pid, protocol: tcp ? "tcp" : "udp", address: address, port: port, state: tcp ? "listening" : "bound"))
                }
            } catch { result.gaps.append(gap("socket_table_unavailable", pid, "A protocol socket table could not be read.")) }
        }
        return result
    }

    private static func linuxAddress(_ hex: String) -> String? {
        guard hex.count == 8 || hex.count == 32 else { return nil }
        var bytes = [UInt8]()
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 8)
            guard var word = UInt32(hex[index..<end], radix: 16) else { return nil }
            withUnsafeBytes(of: &word) { bytes += $0 }
            index = end
        }
        var output = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let family = bytes.count == 4 ? AF_INET : AF_INET6
        guard bytes.withUnsafeBytes({ inet_ntop(family, $0.baseAddress, &output, socklen_t(output.count)) }) != nil else { return nil }
        return String(decoding: output.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
    #endif
}
