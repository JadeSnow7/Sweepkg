/// Own one outstanding observation per window or panel. Replacing or cancelling a request
/// invalidates late completions even when a platform probe cannot be interrupted immediately.
public actor ObservationSession<Value: Sendable> {
    public enum State: Sendable {
        case idle, loading, cancelled
        case ready(Value)
        case failed(String)
    }

    public private(set) var state: State = .idle
    private var generation: UInt64 = 0
    private var active: Task<Value, Error>?

    public init() {}

    public func cancel() {
        guard let active else { return }
        generation &+= 1
        active.cancel()
        self.active = nil
        state = .cancelled
    }

    public func load(_ read: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        active?.cancel()
        generation &+= 1
        let ticket = generation
        state = .loading
        let task = Task {
            try Task.checkCancellation()
            let value = try await read()
            try Task.checkCancellation()
            return value
        }
        active = task
        defer { if ticket == generation { active = nil } }
        do {
            let value = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard ticket == generation else { throw CancellationError() }
            state = .ready(value)
            return value
        } catch {
            guard ticket == generation else { throw CancellationError() }
            if error is CancellationError || Task.isCancelled {
                state = .cancelled
                throw CancellationError()
            }
            state = .failed(String(describing: error))
            throw error
        }
    }
}
