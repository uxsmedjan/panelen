import Foundation
import Network

/// Another Mac running Panelpair, as it announces itself on the local network.
struct Peer: Equatable, Sendable {
    let id: String
    let name: String
    /// The display input this Mac is connected to.
    let input: Int
    /// `DDCDisplay.identity` of the display this Mac is connected to.
    let display: String
}

/// Finds other Macs running Panelpair with Bonjour. Each Mac advertises a service whose
/// TXT record carries its input and display identity, so no connection is ever opened:
/// the listener exists only to own the advertisement and refuses every connection.
@MainActor
final class PeerDiscovery {
    static let serviceType = "_panelpair._tcp"

    var onChange: (([Peer]) -> Void)?

    private let instanceID: String
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var advertisedRecord: [String: String]?

    init(instanceID: String) {
        self.instanceID = instanceID
        startBrowsing()
    }

    /// Advertises this Mac. Re-advertises only when the name, input or display changed.
    func advertise(name: String, input: Int, display: String) {
        let record = ["id": instanceID, "input": String(input), "display": display, "name": name]
        guard record != advertisedRecord else { return }
        stopAdvertising()
        guard let listener = try? NWListener(using: .tcp) else { return }
        listener.service = NWListener.Service(name: name, type: Self.serviceType, txtRecord: NWTXTRecord(record))
        listener.newConnectionHandler = { connection in connection.cancel() }
        // Forget a failed advertisement, so the next call to `advertise` tries again.
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard case .failed = state else { return }
            MainActor.assumeIsolated {
                if self?.listener === listener { self?.stopAdvertising() }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
        advertisedRecord = record
    }

    func stopAdvertising() {
        listener?.cancel()
        listener = nil
        advertisedRecord = nil
    }

    /// Stops advertising and browsing for good. Create a new instance to start again.
    func stop() {
        stopAdvertising()
        browser?.cancel()
        browser = nil
        onChange = nil
    }

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        let instanceID = instanceID
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let peers = results.compactMap { result -> Peer? in
                guard case let .bonjour(record) = result.metadata,
                      let id = record["id"], id != instanceID,
                      let name = record["name"],
                      let display = record["display"],
                      let input = record["input"].flatMap(Int.init), InputSource(rawValue: input) != nil
                else { return nil }
                return Peer(id: id, name: name, input: input, display: display)
            }
            // The browser runs on the main queue.
            MainActor.assumeIsolated { self?.onChange?(peers) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }
}
