import Foundation

/// One cancellable evaluation per view. Superseded work cannot publish, even
/// if cancellation arrived while Foundation was finishing a string search.
@MainActor
final class LatestSearchJob<Result: Sendable> {
    private var worker: Task<Result?, Never>?
    private var delivery: Task<Void, Never>?

    @discardableResult
    func submit(_ evaluate: @escaping @Sendable () -> Result?,
                publish: @escaping @MainActor (Result) -> Void) -> Task<Void, Never> {
        self.cancel()
        let worker = Task.detached(priority: .userInitiated) { evaluate() }
        self.worker = worker
        let delivery = Task { [weak self] in
            let result = await worker.value
            guard let self, !Task.isCancelled else { return }
            self.worker = nil
            self.delivery = nil
            if let result { publish(result) }
        }
        self.delivery = delivery
        return delivery
    }

    func cancel() {
        self.worker?.cancel()
        self.delivery?.cancel()
        self.worker = nil
        self.delivery = nil
    }

    deinit {
        self.worker?.cancel()
        self.delivery?.cancel()
    }
}
