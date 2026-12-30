#if os(iOS) || targetEnvironment(macCatalyst)
import Darwin
import Foundation
import Network

/// Resolve only the HAP service advertising the ID read via HomeKit.
/// A TXT record is a routing hint. The authenticated connection still has to
/// prove the accessory identity. Do not probe other addresses on the LAN.
@MainActor
final class BonjourLookup: NSObject, @preconcurrency NetServiceDelegate {
    private let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_hap._tcp", domain: "local."), using: .tcp)
    private var service: NetService?
    private var pending: CheckedContinuation<String, Error>?
    private var deadline: Task<Void, Never>?

    func resolve(id: String) async throws -> String {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    Task { @MainActor [weak self] in self?.match(id: id, results: results) }
                }
                browser.stateUpdateHandler = { [weak self] state in
                    if case .failed = state {
                        Task { @MainActor [weak self] in self?.finish(.failure(PairingFailure.addressUnavailable)) }
                    }
                }
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(12)) } catch { return }
                    self?.finish(.failure(PairingFailure.addressUnavailable))
                }
                browser.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func match(id: String, results: Set<NWBrowser.Result>) {
        guard pending != nil, service == nil else { return }
        for result in results {
            guard case let .bonjour(txt) = result.metadata, txt["id"]?.uppercased() == id.uppercased(),
                  case let .service(name, type, domain, _) = result.endpoint else { continue }
            let match = NetService(domain: domain, type: type.hasSuffix(".") ? type : type + ".", name: name)
            service = match
            match.delegate = self
            match.resolve(withTimeout: 8)
            return
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        for data in sender.addresses ?? [] where data.count >= MemoryLayout<sockaddr_in>.size {
            let socket = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard socket.sin_family == AF_INET else { continue }
            let bytes = withUnsafeBytes(of: socket.sin_addr) { Data($0) }
            let address = bytes.map(String.init).joined(separator: ".")
            if GoIPWiFi.localIP(address) != nil {
                finish(.success(address))
                return
            }
        }
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        finish(.failure(PairingFailure.addressUnavailable))
    }

    private func finish(_ result: Result<String, Error>) {
        guard let pending else { return }
        self.pending = nil
        deadline?.cancel()
        browser.cancel()
        service?.stop()
        pending.resume(with: result)
    }
}
#endif
