import Foundation
import Network

/// Local Wi-Fi discovery and Get ID before controller authentication.
/// The server's unauthenticated ID is a discovery hint, never a trust anchor.
enum GoIPWiFi {
    static let port: UInt16 = 50008
    static let request = Data([0xce,71,73,80,49,0xce,0,0,0,14,1,1,0xc2,1])
    struct DiscoveryID: Equatable, Sendable, CustomStringConvertible {
        private let text: String
        fileprivate init(_ text: String) { self.text = text.uppercased() }
        var description: String { "Local switch ID (redacted)" }
        func matches(_ serviceData: Data) -> Bool {
            MasterPairing.identifier(serviceData) == Data(text.utf8)
        }
    }
    enum Result: Equatable, Sendable {
        case invalidAddress, unavailable, timedOut, invalidReply, rejected(UInt32), found(DiscoveryID), setupStarted
    }

    static func parse(_ data: Data) -> Result {
        guard let h = GoIPHeader(data), h.operation == .commandReply, !h.multipart, h.sequence == 1,
              let code = UInt32(exactly:h.code) else { return .invalidReply }
        if code != 0 { return h.bodyOffset == data.count ? .rejected(code) : .invalidReply }
        let rest = data.dropFirst(h.bodyOffset)
        guard rest.count == 18, rest.first == 0xb1 else { return .invalidReply }
        for (i,byte) in rest.dropFirst().enumerated() {
            if i % 3 == 2 {
                if byte != 58 { return .invalidReply }
            } else if !((48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)) {
                return .invalidReply
            }
        }
        return .found(DiscoveryID(String(decoding: rest.dropFirst(), as: UTF8.self)))
    }

    static func classifySetup(_ data: Data) -> Result {
        switch PairSetupStart.result(data) {
        case .setupStarted: return .setupStarted
        case .notInProximity: return .rejected(0x8018)
        case .unavailable: return .rejected(0x8015)
        case .rejected(let status): return .rejected(status.code)
        case .inconclusive: return .invalidReply
        }
    }

    static func localIP(_ text: String) -> IPv4Address? {
        guard let ip = IPv4Address(text), ip.rawValue.count == 4 else { return nil }
        let b = Array(ip.rawValue)
        guard b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) ||
              (b[0] == 192 && b[1] == 168) else { return nil }
        guard b[3] != 255 && b[3] != 0 else { return nil }
        return ip
    }

    static func check(address: String) async -> Result {
        guard let ip = localIP(address) else { return .invalidAddress }
        return await withCheckedContinuation { callback in
            Lookup(ip, callback).start()
        }
    }

    // All mutable state is confined to the connection queue after start().
    private final class Lookup: @unchecked Sendable {
        let queue = DispatchQueue(label:"IDeviceKit.GoIPWiFi.GetId")
        let connection: NWConnection
        var sent = false
        var result: CheckedContinuation<Result,Never>?
        init(_ ip: IPv4Address,_ result: CheckedContinuation<Result,Never>) {
            connection = NWConnection(host:.ipv4(ip),port:NWEndpoint.Port(rawValue:port)!,using:.tcp)
            self.result = result
        }
        func start() {
            connection.stateUpdateHandler = { [self] state in
                guard result != nil else { return }
                switch state {
                case .ready where !sent:
                    sent = true
                    connection.send(content:request, completion:.contentProcessed { [self] error in
                        if error != nil { finish(.unavailable) } else { header() }
                    })
                case .failed, .cancelled: finish(.unavailable)
                default: break
                }
            }
            queue.asyncAfter(deadline:.now()+12) { [weak self] in self?.finish(.timedOut) }
            connection.start(queue:queue)
        }
        func header() {
            guard result != nil else { return }
            connection.receive(minimumIncompleteLength:10,maximumLength:10) { [self] data,_,_,_ in
                guard result != nil else { return }
                guard let data, data.count == 10, data.prefix(6) == request.prefix(6) else {
                    finish(.invalidReply); return
                }
                let size = data.suffix(4).reduce(0) { ($0 << 8) | Int($1) }
                guard (14...4096).contains(size) else { finish(.invalidReply); return }
                connection.receive(minimumIncompleteLength:size-10, maximumLength:size-10) { [self] body,_,_,_ in
                    guard let body, body.count == size-10 else { finish(.invalidReply); return }
                    finish(parse(data+body))
                }
            }
        }
        func finish(_ value: Result) {
            guard let result else { return }
            self.result = nil
            connection.stateUpdateHandler = nil
            connection.cancel()
            result.resume(returning:value)
        }
    }
}
