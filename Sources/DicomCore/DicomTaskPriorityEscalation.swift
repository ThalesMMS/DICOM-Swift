//
//  DicomTaskPriorityEscalation.swift
//  DicomCore
//
//  Passes a rise of a caller's priority on to the unstructured task that works for it. The runtime does so by itself
//  only for a caller awaiting the task's value, not for one suspended in a continuation.
//
//  Thales Matheus Mendonça Santos — December 2026
//

/// Runs `operation` and tells `onRaise` the new priority each time the current task's rises meanwhile. Systems before
/// the 26 releases do not report it.
func withPriorityEscalation<Value>(
    isolation: isolated (any Actor)? = #isolation,
    _ operation: () async throws -> Value,
    onRaise: @Sendable (TaskPriority) -> Void
) async throws -> Value {
    if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
        return try await withTaskPriorityEscalationHandler(operation: operation) { _, raised in onRaise(raised) }
    }
    return try await operation()
}

extension Task {
    /// Raises the task to `priority` where the system can; a lower one changes nothing.
    func raisePriority(to priority: TaskPriority) {
        if #available(macOS 26.0, iOS 26.0, tvOS 26.0, watchOS 26.0, visionOS 26.0, *) {
            escalatePriority(to: priority)
        }
    }
}
