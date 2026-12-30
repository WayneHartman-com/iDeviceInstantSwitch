import Foundation

/// The secondary status service exposes 087CE302 as an enum and 087CE303
/// as an array of maps. State 6 has different meanings in these two fields.
enum SecondaryStatus {
    static func reverifyingUnreachablePeer(state: Int, metadata: Data, table: Data) -> Bool {
        guard state == 6, let peers = try? PeerTable(table), peers.occupied.count == 1,
              !metadata.isEmpty, metadata.count <= 4096 else { return false }
        guard let records = try? statuses(metadata), records.count == 1 else { return false }
        return records[peers.occupied[0]] == 1
    }

    static func ids(_ metadata: Data, withStatus expected: Int) throws -> Set<Data> {
        Set(try statuses(metadata).compactMap { $0.value == expected ? $0.key : nil })
    }

    static func statuses(_ metadata: Data) throws -> [Data: Int] {
        guard metadata.count <= 4096 else { throw PairingFailure.invalidResponse }
        var reader = RecordLayout.Reader(bytes: Array(metadata))
        let count = try reader.collectionCount(0x90, 0xdc)
        guard count <= 2 else { throw PairingFailure.invalidResponse }
        var records = [Data: Int]()
        for _ in 0..<count {
            let fields = try reader.collectionCount(0x80, 0xde)
            var seen = Set<Int>()
            var status: Int?
            var peer: Data?
            for _ in 0..<fields {
                guard let key = reader.integer(), seen.insert(key).inserted else {
                    throw PairingFailure.invalidResponse
                }
                switch key {
                case 1:
                    guard let code = reader.integer() else { throw PairingFailure.invalidResponse }
                    status = code
                case 9:
                    guard let tag = reader.size(1) else { throw PairingFailure.invalidResponse }
                    let length: Int?
                    switch tag {
                    case 160...191: length = tag - 160
                    case 196...198: length = reader.size(1 << (tag - 196))
                    case 217...219: length = reader.size(1 << (tag - 217))
                    default: throw PairingFailure.invalidResponse
                    }
                    guard length == 17, let bytes = reader.take(17),
                          bytes.enumerated().allSatisfy({ index, byte in
                              index % 3 == 2 ? byte == 58 :
                                  (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
                          }) else {
                        throw PairingFailure.invalidResponse
                    }
                    peer = Data(bytes.map { (97...102).contains($0) ? $0 - 32 : $0 })
                default:
                    guard reader.node(0) != nil else { throw PairingFailure.invalidResponse }
                }
            }
            guard let peer, let status, records[peer] == nil,
                  peer != Data("00:00:00:00:00:00".utf8), peer != Data("FF:FF:FF:FF:FF:FF".utf8)
            else { throw PairingFailure.invalidResponse }
            records[peer] = status
        }
        guard reader.offset == reader.bytes.count else { throw PairingFailure.invalidResponse }
        return records
    }
}
