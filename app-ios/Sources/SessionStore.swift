import Foundation

/// One saved hub and what the app knows about it now.
struct HubState: Equatable, Identifiable {
    let addresses: [String]
    /// The address in use, and the machine that answered there.
    var address: String?
    var node: String?
    var terminals: [Terminal] = []
    var problem: String?
    /// The first address names the hub.
    var id: String { addresses[0] }
    var name: String { node ?? URL(string: addresses[0])?.host ?? addresses[0] }
}

/// The sessions of all saved hubs.
@MainActor
final class SessionStore: ObservableObject {
    @Published private(set) var hubs: [HubState] = []

    var terminals: [(hub: String, terminal: Terminal)] {
        hubs.flatMap { hub in hub.terminals.map { (hub: hub.id, terminal: $0) } }
    }

    func use(_ saved: [[String]]) { hubs = Self.entries(saved, keeping: hubs) }

    /// After a change of network, Tailscale gets the first turn again.
    func leaveHomeAddresses(pins: LanPins = .shared) { hubs = Self.withoutHomeAddresses(hubs, pins: pins) }

    nonisolated static func withoutHomeAddresses(_ hubs: [HubState], pins: LanPins) -> [HubState] {
        hubs.map { hub in
            var hub = hub
            if let address = hub.address, pins.pin(for: address) != nil { hub.address = nil }
            return hub
        }
    }

    /// One entry for each saved hub. A hub with the same addresses keeps what is known about it.
    nonisolated static func entries(_ saved: [[String]], keeping old: [HubState]) -> [HubState] {
        saved.map { addresses in old.first { $0.addresses == addresses } ?? HubState(addresses: addresses) }
    }

    /// Each hub shows as soon as it answers: a hub that is down must not delay the others.
    func refresh() async {
        await withTaskGroup(of: HubState.self) { group in
            for hub in hubs { group.addTask { await Self.load(hub) } }
            for await fresh in group {
                // A cancelled question looks like a hub that is down.
                if Task.isCancelled { return }
                if let index = hubs.firstIndex(where: { $0.addresses == fresh.addresses }) { saw(fresh, at: index) }
            }
        }
    }

    /// A fresh list also tells the answer buttons which hidden questions are gone, with or without a session open.
    private func saw(_ fresh: HubState, at index: Int) {
        hubs[index] = fresh
        AnswerMemory.shared.saw(fresh.terminals.map { (TerminalRef(hub: fresh.id, id: $0.id), $0) })
    }

    /// Ask each hub again and again until the task ends. Each hub has its own turn, so one that is down does not
    /// make the others old.
    func watch(every nanoseconds: UInt64 = 4_000_000_000) async {
        await withTaskGroup(of: Void.self) { group in
            for id in hubs.map(\.id) {
                group.addTask {
                    while !Task.isCancelled {
                        await self.refresh(id)
                        try? await Task.sleep(nanoseconds: nanoseconds)
                    }
                }
            }
        }
    }

    func refresh(_ id: String) async {
        guard let hub = hubs.first(where: { $0.id == id }) else { return }
        let fresh = await Self.load(hub)
        // A cancelled question looks like a hub that is down.
        if Task.isCancelled { return }
        if let index = hubs.firstIndex(where: { $0.addresses == fresh.addresses }) { saw(fresh, at: index) }
    }

    nonisolated static func load(_ old: HubState) async -> HubState {
        var hub = old
        if let address = hub.address, let list = try? await list(address) {
            (hub.terminals, hub.problem) = (list, nil)
            return hub
        }
        // First time, or the address in use failed: ask each address, and take only the same machine.
        let answers = await HubProbe.ask(hub.addresses, expected: hub.node)
        let best = HubRoute.choose(answers, first: hub.id, expected: hub.node, current: hub.address)
        guard let best else {
            // Old states would mislead, so they go.
            (hub.address, hub.terminals) = (nil, [])
            hub.problem = "No address answers. Open Tailscale on this device and make sure that it is connected."
                + " Then make sure that Tailscale and the hub run on that Mac."
            return hub
        }
        (hub.address, hub.node) = (best.address, best.node)
        do {
            (hub.terminals, hub.problem) = (try await list(best.address), nil)
        } catch {
            (hub.terminals, hub.problem) = ([], error.localizedDescription)
        }
        return hub
    }

    private nonisolated static func list(_ address: String) async throws -> [Terminal] {
        try await HubClient(base: address).get(Paths.terminals, as: [Terminal].self, timeout: 5)
    }

    /// Start a session on a hub. Returns its terminal id there.
    func start(_ new: NewSession, on hub: HubState) async throws -> Int64 {
        struct Started: Decodable, Sendable { let id: Int64 }
        guard let address = hub.address else { throw HubError("That Mac is not connected.") }
        let reply = try await HubClient(base: address).post(Paths.newTerminal, form: new.form, as: Started.self)
        // Only this hub: a hub that is down must not delay the new session.
        let fresh = await Self.load(hub)
        if let index = hubs.firstIndex(where: { $0.addresses == fresh.addresses }) { hubs[index] = fresh }
        return reply.id
    }
}
