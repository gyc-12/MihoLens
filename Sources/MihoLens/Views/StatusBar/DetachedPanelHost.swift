import AppKit
import SwiftUI

/// Hot-reopen cache for one detached, inactive panel. A keyed expiry and a
/// memory-pressure eviction prevent hidden hosting trees becoming permanent.
@MainActor
final class DetachedPanelHost<Root: View, Scope: Equatable> {
    private let retention: Duration
    private var held: (host: NSHostingController<Root>, scope: Scope, expires: ContinuousClock.Instant)?
    private var expiryTask: Task<Void, Never>?
    private var pressure: (any DispatchSourceMemoryPressure)?

    init(retention: Duration) {
        self.retention = retention
    }

    func keepDetached(_ host: NSHostingController<Root>, scope: Scope) {
        self.discard()
        guard host.view.window == nil else { return }
        let expires = ContinuousClock.now + self.retention
        self.held = (host, scope, expires)
        self.expiryTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: expires) } catch { return }
            guard !Task.isCancelled, let self, self.held?.expires == expires else { return }
            self.discard()
        }

        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.discard() }
        }
        self.pressure = pressure
        pressure.activate()
    }

    func take(scope: Scope) -> NSHostingController<Root>? {
        defer { self.discard() }
        guard let held = self.held, held.scope == scope, ContinuousClock.now < held.expires else { return nil }
        return held.host
    }

    func discard() {
        self.expiryTask?.cancel()
        self.expiryTask = nil
        self.pressure?.cancel()
        self.pressure = nil
        self.held = nil
    }
}
