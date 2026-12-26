import Foundation
import Synchronization

final class Cancellation: Sendable {
  private let isCancelled = Atomic(false)

  func cancel() { isCancelled.store(true, ordering: .relaxed) }

  func check() throws { if isCancelled.load(ordering: .relaxed) { throw CancellationError() } }
}

final class LayoutQueue: Sendable {
  private let queue = DispatchQueue(
    label: "markdown.pagination", qos: .userInitiated, autoreleaseFrequency: .workItem)

  func run<Result: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> Result) async throws -> Result {
    let cancellation = Cancellation()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          continuation.resume(
            with: Swift.Result {
              try cancellation.check()
              return try work(cancellation)
            })
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }
}
