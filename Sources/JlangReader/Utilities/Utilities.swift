import Foundation

extension String {
    /// Collapses consecutive whitespace and trims leading/trailing whitespace.
    var collapsedWhitespace: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Lowercases and removes diacritics for Polish search/matching, including `ł` → `l`.
    var polishSearchFolded: String {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pl_PL"))
            .replacingOccurrences(of: "ł", with: "l")
    }
}

/// Runs a detached task while forwarding cancellation from the caller's task.
public func runDetached<T: Sendable>(
    priority: TaskPriority? = nil,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let worker = Task.detached(priority: priority, operation: operation)
    return try await withTaskCancellationHandler {
        try await worker.value
    } onCancel: {
        worker.cancel()
    }
}

/// Runs a non-throwing detached task while forwarding cancellation from the caller's task.
public func runDetached<T: Sendable>(
    priority: TaskPriority? = nil,
    operation: @escaping @Sendable () async -> T
) async -> T {
    let worker = Task.detached(priority: priority, operation: operation)
    return await withTaskCancellationHandler {
        await worker.value
    } onCancel: {
        worker.cancel()
    }
}
