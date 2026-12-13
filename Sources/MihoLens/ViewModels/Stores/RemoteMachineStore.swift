import Foundation

enum MachineConnectionStatus: Equatable {
    case unknown
    case checking
    case connected(version: String)
    case failed(reason: String)

    var isConnected: Bool {
        if case .connected = self {
            return true
        }
        return false
    }
}

@MainActor
final class RemoteMachineStore: ObservableObject {
    private static let storageKey = "miholens.remote.machines"
    private static let activeTargetKey = "miholens.remote.active_target_id"

    private let defaults: UserDefaults
    private let session: URLSession

    @Published var machines: [RemoteMachine] = []
    @Published var activeTargetID: UUID?
    @Published var machineStatuses: [UUID: MachineConnectionStatus] = [:]

    private struct Probe {
        let generation: Int
        let forSelection: Bool
        let task: Task<MachineConnectionStatus, Never>
    }

    private var connectivityTimer: Task<Void, Never>?
    private var probes: [UUID: Probe] = [:]
    private var nextProbeGeneration = 0

    var activeTarget: MachineTarget {
        guard let id = self.activeTargetID,
              let machine = self.machines.first(where: { $0.id == id })
        else {
            return .local
        }
        return .remote(machine)
    }

    init(session: URLSession, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.session = session
        self.machines = Self.loadMachines(from: defaults)
        self.activeTargetID = Self.loadActiveTargetID(from: defaults)
    }

    deinit {
        connectivityTimer?.cancel()
        for probe in probes.values {
            probe.task.cancel()
        }
    }

    func addMachine(_ machine: RemoteMachine) {
        self.machines.append(machine)
        self.persist()
    }

    func updateMachine(_ machine: RemoteMachine) {
        guard let index = self.machines.firstIndex(where: { $0.id == machine.id }) else { return }
        if !self.machines[index].hasSameConnection(as: machine) {
            self.cancelProbe(for: machine.id)
            self.machineStatuses[machine.id] = .unknown
        }
        self.machines[index] = machine
        self.persist()
    }

    func removeMachine(id: UUID) {
        self.cancelProbe(for: id)
        self.machineStatuses.removeValue(forKey: id)
        self.machines.removeAll { $0.id == id }
        if self.activeTargetID == id {
            self.activeTargetID = nil
            self.persistActiveTarget()
        }
        self.persist()
    }

    func selectTarget(_ target: MachineTarget) {
        switch target {
        case .local:
            self.activeTargetID = nil
        case let .remote(machine):
            self.activeTargetID = machine.id
        }
        self.persistActiveTarget()
    }

    func resetActiveTarget() {
        self.activeTargetID = nil
        self.persistActiveTarget()
    }

    func statusFor(_ id: UUID) -> MachineConnectionStatus {
        self.machineStatuses[id] ?? .unknown
    }

    func checkAllConnectivity() {
        for machine in self.machines {
            self.checkConnectivity(for: machine)
        }
    }

    func checkConnectivity(for machine: RemoteMachine) {
        guard self.probes[machine.id] == nil else { return }
        _ = self.startProbe(for: machine, forSelection: false)
    }

    @discardableResult
    func refreshConnectivity(for machine: RemoteMachine) async -> MachineConnectionStatus {
        for (id, probe) in self.probes where probe.forSelection {
            self.cancelProbe(for: id)
        }
        return await self.startProbe(for: machine, forSelection: true).value
    }

    func testConnection(to machine: RemoteMachine) async -> MachineConnectionStatus {
        await Self.probe(machine: machine, session: self.session)
    }

    func startPeriodicConnectivityChecks() {
        self.stopPeriodicConnectivityChecks()
        self.checkAllConnectivity()
        self.connectivityTimer = Task { [weak self] in
            while !Task.isCancelled {
                guard await (try? Task.sleep(nanoseconds: 5_000_000_000)) != nil else { return }
                self?.checkAllConnectivity()
            }
        }
    }

    func stopPeriodicConnectivityChecks(includingSelection: Bool = false) {
        self.connectivityTimer?.cancel()
        self.connectivityTimer = nil
        for (id, probe) in self.probes where includingSelection || !probe.forSelection {
            self.cancelProbe(for: id)
        }
    }

    private func startProbe(for machine: RemoteMachine, forSelection: Bool) -> Task<MachineConnectionStatus, Never> {
        guard self.machines.contains(machine) else { return Task { .unknown } }

        self.cancelProbe(for: machine.id)
        self.nextProbeGeneration += 1
        let generation = self.nextProbeGeneration
        self.machineStatuses[machine.id] = .checking

        let session = self.session
        let task = Task { [weak self] in
            let status = await Self.probe(machine: machine, session: session)
            guard let self, !Task.isCancelled,
                  self.probes[machine.id]?.generation == generation,
                  self.machines.contains(where: { $0.id == machine.id && $0.hasSameConnection(as: machine) })
            else { return MachineConnectionStatus.unknown }

            if self.machineStatuses[machine.id] != status {
                self.machineStatuses[machine.id] = status
            }
            self.probes[machine.id] = nil
            return status
        }
        self.probes[machine.id] = Probe(generation: generation, forSelection: forSelection, task: task)
        return task
    }

    private func cancelProbe(for id: UUID) {
        guard let probe = self.probes.removeValue(forKey: id) else { return }
        probe.task.cancel()
        if self.machineStatuses[id] == .checking { self.machineStatuses[id] = .unknown }
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(self.machines) else { return }
        self.defaults.set(data, forKey: Self.storageKey)
    }

    private func persistActiveTarget() {
        if let id = self.activeTargetID {
            self.defaults.set(id.uuidString, forKey: Self.activeTargetKey)
        } else {
            self.defaults.removeObject(forKey: Self.activeTargetKey)
        }
    }

    private static func loadMachines(from defaults: UserDefaults) -> [RemoteMachine] {
        guard let data = defaults.data(forKey: storageKey),
              let machines = try? JSONDecoder().decode([RemoteMachine].self, from: data)
        else {
            return []
        }
        return machines
    }

    private static func loadActiveTargetID(from defaults: UserDefaults) -> UUID? {
        guard let string = defaults.string(forKey: activeTargetKey) else { return nil }
        return UUID(uuidString: string)
    }

    private static func probe(machine: RemoteMachine, session: URLSession) async -> MachineConnectionStatus {
        let timeoutInterval: TimeInterval = 1
        let address = machine.controllerAddress
        let base = address.contains("://") ? address : "http://\(address)"
        guard let url = URL(string: "\(base)/version") else {
            return .failed(reason: "Invalid URL")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeoutInterval
        if let secret = machine.secret, !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }

        do {
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()

            guard let httpResponse = response as? HTTPURLResponse else {
                return .failed(reason: "No HTTP response")
            }
            if httpResponse.statusCode == 401 {
                return .failed(reason: "Auth failed (401)")
            }
            guard httpResponse.statusCode == 200 else {
                return .failed(reason: "HTTP \(httpResponse.statusCode)")
            }
            if let json = try? JSONDecoder().decode([String: String].self, from: data),
               let version = json["version"]
            {
                return .connected(version: version)
            }
            return .connected(version: "OK")
        } catch is CancellationError {
            return .unknown
        } catch let error as URLError {
            switch error.code {
            case .cancelled:
                return .unknown
            case .timedOut:
                return .failed(reason: "Timeout")
            case .cannotConnectToHost:
                return .failed(reason: "Connection refused")
            case .networkConnectionLost:
                return .failed(reason: "Connection lost")
            default:
                return .failed(reason: error.localizedDescription)
            }
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }
}
