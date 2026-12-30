import Foundation

/// A directed scan accepts one binary pairing ID.
/// The radio address is used only to correlate the result on this connection.
struct RemoteSignal {
    struct Match {
        let rssi: Int
        let radio: Data
    }
    private let id: Data
    init(_ remote: Data) throws {
        guard remote.count == 6, Set(remote) != [0], Set(remote) != [255],
              let id = MasterPairing.identifier(remote) else { throw PairingFailure.invalidRemote }
        self.id = id
    }

    func start(sequence: UInt64) -> Data {
        var frame = GoIPWiFi.request.prefix(11)
        MasterPairing.appendUnsigned(sequence, to: &frame)
        frame.append(contentsOf: [0xc2, 25, 0xc4, 17])
        frame.append(id)
        frame[9] = UInt8(frame.count)
        return frame
    }

    static func stop(sequence: UInt64) -> Data {
        var frame = GoIPWiFi.request.prefix(11)
        MasterPairing.appendUnsigned(sequence, to: &frame)
        frame.append(contentsOf: [0xc2, 26])
        frame[9] = UInt8(frame.count)
        return frame
    }

    // Scan results use key 2 for the pairing ID, 7 for
    // the distinct radio address and 8 for signed RSSI. Never match on 7.
    func match(in data: Data) throws -> Match? {
        guard let h = GoIPHeader(data), h.type == 9, h.code == 5, !h.multipart else {
            throw PairingFailure.invalidResponse
        }
        var reader = RecordLayout.Reader(bytes: Array(data.dropFirst(h.bodyOffset)))
        let count = try reader.collectionCount(0x90, 0xdc)
        var match: Match?
        for _ in 0..<count {
            let fields = try reader.collectionCount(0x80, 0xde)
            var selected = false
            var rssi: Int?
            var radio: Data?
            var seen = Set<Int>()
            for _ in 0..<fields {
                guard let key = reader.integer(), seen.insert(key).inserted else {
                    throw PairingFailure.invalidResponse
                }
                switch key {
                case 2:
                    guard let tag = reader.size(1), (196...198).contains(tag),
                          let n = reader.size(1 << (tag - 196)), let value = reader.take(n) else {
                        throw PairingFailure.invalidResponse
                    }
                    selected = value.map { (97...102).contains($0) ? $0 - 32 : $0 }.elementsEqual(id)
                case 7:
                    guard let tag = reader.size(1), (196...198).contains(tag),
                          reader.size(1 << (tag - 196)) == 6, let bytes = reader.take(6)
                    else { throw PairingFailure.invalidResponse }
                    radio = Data(bytes)
                case 8:
                    guard let value = reader.integer() else { throw PairingFailure.invalidResponse }
                    rssi = value
                default:
                    guard reader.node(0) != nil else { throw PairingFailure.invalidResponse }
                }
            }
            if selected {
                guard let rssi, (-127...20).contains(rssi), let radio,
                      Set(radio) != [0], Set(radio) != [255],
                      match == nil || match?.radio == radio else { throw PairingFailure.invalidResponse }
                match = Match(rssi: rssi, radio: radio)
            }
        }
        guard reader.offset == reader.bytes.count else { throw PairingFailure.invalidResponse }
        return match
    }
}
