import Foundation
import Network

/// Counts the changes of the network, for example from mobile data to the Wi-Fi at home. A connection from
/// before a change is often dead, so the app connects again after each one.
@MainActor
final class NetworkWatch: ObservableObject {
    @Published private(set) var changes = 0
    private let monitor = NWPathMonitor()
    private var last: String?

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let now = "\(path.status) \(path.availableInterfaces.map(\.name).joined(separator: ","))"
            Task { @MainActor in self?.saw(now) }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    deinit { monitor.cancel() }

    private func saw(_ now: String) {
        if let last, last != now {
            // An idle connection that the app keeps can be dead now.
            HubClient.session.flush {}
            changes += 1
        }
        last = now
    }
}
