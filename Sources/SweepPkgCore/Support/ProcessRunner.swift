import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum TerminationReason: Sendable, Equatable {
    case exit
    case signal(Int32)
    case timeout
    case startFailed
}

public struct CommandResult: Sendable {
    public let exitCode: Int32?
    public let terminationStatus: Int32?
    public let stdout: Data
    public let stderr: Data
    public let stdoutTruncated: Bool
    public let stderrTruncated: Bool
    public let outputMayBeIncomplete: Bool
    public let reason: TerminationReason

    public init(
        exitCode: Int32?, terminationStatus: Int32?, stdout: Data, stderr: Data,
        stdoutTruncated: Bool, stderrTruncated: Bool, outputMayBeIncomplete: Bool,
        reason: TerminationReason
    ) {
        self.exitCode = exitCode
        self.terminationStatus = terminationStatus
        self.stdout = stdout
        self.stderr = stderr
        self.stdoutTruncated = stdoutTruncated
        self.stderrTruncated = stderrTruncated
        self.outputMayBeIncomplete = outputMayBeIncomplete
        self.reason = reason
    }
}

public struct ProcessRunnerConfig: Sendable {
    public let maxOutputSize: Int
    public let timeout: TimeInterval
    /// Opt in only for read probes. Cancelling an observer must not interrupt a mutation in flight.
    public let cancelOnTaskCancellation: Bool

    public static let packageFinder = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 60, cancelOnTaskCancellation: true)
    public static let operation = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 300)
    public static let production = Self(maxOutputSize: 10 * 1024 * 1024, timeout: 30)
    public static let testing = Self(maxOutputSize: 256 * 1024, timeout: 5)

    public init(maxOutputSize: Int, timeout: TimeInterval, cancelOnTaskCancellation: Bool = false) {
        precondition(maxOutputSize >= 0 && timeout.isFinite && timeout >= 0)
        self.maxOutputSize = maxOutputSize
        self.timeout = timeout
        self.cancelOnTaskCancellation = cancelOnTaskCancellation
    }

    public static func canonicalize(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

public protocol CommandRunning: Sendable {
    func run(executable: String, arguments: [String], environment: [String: String]) async -> CommandResult
}

extension CommandRunning {
    public func run(executable: String, arguments: [String]) async -> CommandResult {
        await run(executable: executable, arguments: arguments, environment: [:])
    }
}

public final class ProcessRunner: CommandRunning {
    private let config: ProcessRunnerConfig

    public init(config: ProcessRunnerConfig = .production) {
        self.config = config
    }

    public func run(executable: String, arguments: [String], environment: [String: String] = [:]) async -> CommandResult {
        guard let wakeup = try? ExitWakeup() else { return Self.startFailed }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Blocking process waits belong on a dispatch worker, outside Swift's cooperative pool.
                DispatchQueue.global().async {
                    continuation.resume(returning: self.execute(executable, arguments, environment, wakeup: wakeup))
                }
            }
        } onCancel: {
            // The dispatch worker alone owns Process and may stop only its own direct child.
            if self.config.cancelOnTaskCancellation { wakeup.notify(cancelled: true) }
        }
    }

    func execute(_ executable: String, _ arguments: [String], _ environment: [String: String]) -> CommandResult {
        guard let wakeup = try? ExitWakeup() else { return Self.startFailed }
        return execute(executable, arguments, environment, wakeup: wakeup)
    }

    private func execute(_ executable: String, _ arguments: [String], _ environment: [String: String],
                         wakeup: ExitWakeup) -> CommandResult {
        defer { wakeup.closeDescriptors() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let stdout = Pipe()
        let stderr = Pipe()
        defer {
            // Corelibs Foundation can retain the handles after the child has exited.
            for stream in [stdout, stderr] {
                stream.fileHandleForReading.closeFile()
                stream.fileHandleForWriting.closeFile()
            }
        }
        process.standardOutput = stdout
        process.standardError = stderr

        do {
            try setNonblocking(stdout.fileHandleForReading.fileDescriptor)
            try setNonblocking(stderr.fileHandleForReading.fileDescriptor)
        } catch {
            return Self.startFailed
        }
        guard !wakeup.wasCancelled else { return Self.startFailed }
        process.terminationHandler = { _ in wakeup.notify() }
        do {
            try process.run()
        } catch {
            return Self.startFailed
        }

        let deadline = DispatchTime.now() + config.timeout
        return withExtendedLifetime((stdout, stderr)) {
            var pipes = OutputPipes(stdout: stdout, stderr: stderr, limit: config.maxOutputSize)
            func waitForExit(until end: DispatchTime) -> Bool {
                pipes.drain(until: end, exitDescriptor: wakeup.reader)
                // The child can close both streams before exiting.
                return wakeup.event.wait(timeout: end) == .success && wakeup.exitTime != nil
            }

            let stopChild = !waitForExit(until: deadline) && process.isRunning
            if stopChild {
                process.terminate()
                if !waitForExit(until: .now() + .milliseconds(500)) && process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = waitForExit(until: .now() + .milliseconds(500))
                }
            }

            // Descendants can retain a writer beyond the lifetime of the direct child.
            if !process.isRunning {
                let end = max(deadline, (wakeup.exitTime ?? .now()) + .milliseconds(500))
                if config.cancelOnTaskCancellation {
                    // The exit descriptor is already readable. Bound each poll so a late
                    // cancellation also interrupts a pipe retained by a descendant.
                    while pipes.hasOpenStreams && !wakeup.wasCancelled && DispatchTime.now() < end {
                        pipes.drain(until: min(end, .now() + .milliseconds(100)))
                    }
                } else {
                    pipes.drain(until: end)
                }
            }
            let status: Int32? = process.isRunning ? nil : process.terminationStatus
            let cancelled = wakeup.wasCancelled
            let incomplete = stopChild || cancelled
            let reason: TerminationReason
            if status == nil || (stopChild && !cancelled) {
                reason = .timeout
            } else if process.terminationReason == .uncaughtSignal {
                reason = .signal(process.terminationStatus)
            } else {
                reason = .exit
            }
            return CommandResult(
                exitCode: incomplete ? nil : status, terminationStatus: status,
                stdout: pipes.stdout.bytes, stderr: pipes.stderr.bytes,
                stdoutTruncated: pipes.stdout.truncated, stderrTruncated: pipes.stderr.truncated,
                outputMayBeIncomplete: incomplete || !pipes.stdout.reachedEOF || !pipes.stderr.reachedEOF,
                reason: reason
            )
        }
    }

    private static let startFailed = CommandResult(
        exitCode: nil, terminationStatus: nil, stdout: Data(), stderr: Data(),
        stdoutTruncated: false, stderrTruncated: false, outputMayBeIncomplete: true, reason: .startFailed
    )
}

private func setNonblocking(_ fd: Int32) throws {
    let flags = fcntl(fd, F_GETFL)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

private final class ExitWakeup: @unchecked Sendable {
    let reader: Int32
    private let writer: Int32
    let event = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var closed = false
    private var cancelled = false
    var wasCancelled: Bool { lock.withLock { cancelled } }
    private var notifiedAt: DispatchTime?
    var exitTime: DispatchTime? { lock.withLock { notifiedAt } }

    init() throws {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        do {
            for fd in descriptors {
                guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
                try setNonblocking(fd)
            }
        } catch {
            for fd in descriptors { close(fd) }
            throw error
        }
        reader = descriptors[0]
        writer = descriptors[1]
    }

    func notify(cancelled: Bool = false) {
        lock.withLock {
            guard !closed else { return }
            if cancelled { self.cancelled = true } else { notifiedAt = .now() }
            var byte: UInt8 = 1
            // One byte per event (cancellation and exit). Both remain readable until teardown.
            while write(writer, &byte, 1) == -1 && errno == EINTR {}
            event.signal()
        }
    }

    func closeDescriptors() {
        lock.withLock {
            closed = true
            close(writer)
            close(reader)
        }
    }
}

private struct OutputStreamCapture {
    var descriptor: Int32
    var bytes = Data()
    var truncated = false
    var reachedEOF = false

    mutating func consume(events: Int16, buffer: inout [UInt8], limit: Int) {
        guard events != 0 else { return }
        if events & Int16(POLLNVAL) != 0 {
            descriptor = -1
            return
        }
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            let retained = min(count, limit - bytes.count)
            bytes.append(contentsOf: buffer.prefix(retained))
            if retained < count { truncated = true }
        } else if count == 0 {
            reachedEOF = true
            descriptor = -1
        } else if errno != EINTR {
            if (errno == EAGAIN || errno == EWOULDBLOCK) && events & Int16(POLLHUP | POLLERR) == 0 {
                return
            }
            descriptor = -1
        }
    }
}

private struct OutputPipes {
    var stdout: OutputStreamCapture
    var stderr: OutputStreamCapture
    let limit: Int
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    init(stdout: Pipe, stderr: Pipe, limit: Int) {
        self.stdout = OutputStreamCapture(descriptor: stdout.fileHandleForReading.fileDescriptor)
        self.stderr = OutputStreamCapture(descriptor: stderr.fileHandleForReading.fileDescriptor)
        self.limit = limit
    }

    var hasOpenStreams: Bool { stdout.descriptor >= 0 || stderr.descriptor >= 0 }

    mutating func drain(until deadline: DispatchTime, exitDescriptor: Int32 = -1) {
        var fds = [stdout.descriptor, stderr.descriptor, exitDescriptor].map {
            pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
        }
        while hasOpenStreams {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline.uptimeNanoseconds else { return }
            let remaining = deadline.uptimeNanoseconds - now
            let millis = Int32(clamping: (remaining - 1) / 1_000_000 + 1)
            let ready = poll(&fds, nfds_t(fds.count), millis)
            if ready < 0 {
                if errno == EINTR { continue }
                stdout.descriptor = -1
                stderr.descriptor = -1
                return
            }
            // One read per ready stream keeps both writers and the deadline progressing.
            stdout.consume(events: fds[0].revents, buffer: &buffer, limit: limit)
            stderr.consume(events: fds[1].revents, buffer: &buffer, limit: limit)
            fds[0].fd = stdout.descriptor
            fds[1].fd = stderr.descriptor
            if fds[2].revents != 0 { return }
        }
    }
}
