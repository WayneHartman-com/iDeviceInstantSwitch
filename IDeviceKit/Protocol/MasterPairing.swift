import Foundation

/// Encodes master pairing requests and decodes result notifications.
/// Pass only the service-data value for FF1D, excluding the UUID and AD header.
public enum MasterPairing {
    static func hasDiscoveryID(_ serviceData: Data) -> Bool {
        serviceData.count >= 6
    }

    // Keep identifiers out of the API, snapshots and logs.
    static func identifier(_ serviceData: Data) -> Data? {
        guard hasDiscoveryID(serviceData) else { return nil }
        let text = serviceData.prefix(6).map { String(format: "%02X", $0) }.joined(separator: ":")
        return Data(text.utf8)
    }

    /// Construct the application message before transport protection.
    /// The caller supplies both integers. No assumptions about session sequence or IID.
    static func candidate(serviceData: Data, serviceIID: Int64?, sequence: Int64) -> Data? {
        guard sequence >= 0, let id = identifier(serviceData) else { return nil }
        var packet = Data([0xce, 0x47, 0x49, 0x50, 0x31, 0xce, 0, 0, 0, 0, 1])
        appendUnsigned(UInt64(sequence), to: &packet)
        packet.append(contentsOf: [0xc2, 24, serviceIID == nil ? 0x82 : 0x83, 2, 0xc4, 17])
        packet.append(id)
        if let serviceIID {
            guard serviceIID > 0 else { return nil }
            packet.append(1)
            appendUnsigned(UInt64(serviceIID), to: &packet)
        }
        packet.append(contentsOf: [8, 0xd0, 0x81]) // signed -127
        // All modeled frames are under 256 bytes.
        packet[9] = UInt8(packet.count)
        return packet
    }

    static func appendUnsigned(_ n: UInt64, to data: inout Data) {
        if n <= 127 { data.append(UInt8(n)); return }
        let width: Int
        switch n {
        case 128...255: data.append(0xcc); width = 1
        case 256...65535: data.append(0xcd); width = 2
        case 65536...4294967295: data.append(0xce); width = 4
        default: data.append(0xcf); width = 8
        }
        for index in (0..<width).reversed() {
            data.append(UInt8(truncatingIfNeeded: n >> (index * 8)))
        }
    }

    /// Only the result of a type 6 master pairing notification has these semantics.
    public enum Outcome: Equatable, Sendable {
        /// The device reported success (0). Confirm with the peer table.
        case success
        /// No peer capacity (0x8013).
        case full
        /// Pairing unavailable (0x8015).
        case unavailable
        /// The portable device is outside pairing range (0x8018).
        case proximity
        /// The original, otherwise unmapped status.
        case other(Int64)

        /// Original unsigned event status for diagnostics.
        public var code: UInt64 {
            switch self {
            case .success: 0
            case .full: 0x8013
            case .unavailable: 0x8015
            case .proximity: 0x8018
            case .other(let raw): UInt64(bitPattern: raw)
            }
        }

        init(result: Int64) {
            switch result {
            case 0: self = .success
            case 0x8013: self = .full
            case 0x8015: self = .unavailable
            case 0x8018: self = .proximity
            default: self = .other(result)
            }
        }
    }
}

extension MasterPairing {
    /// Accept only a single complete GIP1 type-9 / subtype-6 event with a six-byte
    /// binary ID. The caller supplies
    /// the selected remote's FF1D service data. No identifier leaves this function.
    static func notification(_ data: Data, matching serviceData: Data) -> Outcome? {
        guard hasDiscoveryID(serviceData), data.count <= 42, GIPEnvelope(data) != nil else { return nil }
        var bytes = Array(data.dropFirst(10))[...]
        func number() -> Int64? {
            guard let tag = bytes.popFirst() else { return nil }
            if tag <= 127 { return Int64(tag) }
            guard (0xcc...0xcf).contains(tag) else { return nil }
            let width = 1 << Int(tag - 0xcc)
            guard bytes.count >= width else { return nil }
            let n = bytes.prefix(width).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            bytes = bytes.dropFirst(width)
            return Int64(exactly: n)
        }
        guard number() == 9, number() != nil, bytes.popFirst() == 0xc2, number() == 6,
              bytes.popFirst() == 0xc4, bytes.popFirst() == 6,
              bytes.prefix(6).elementsEqual(serviceData.prefix(6)) else { return nil }
        bytes = bytes.dropFirst(6)
        guard let result = number(), bytes.isEmpty else { return nil }
        return Outcome(result: result)
    }
}

/// Read-only comparison against the observed two-slot IDEV0008 table.
/// No bytes from the identifiers are retained in this result.
struct PairingComparison: Equatable, Sendable {
    struct Match: Equatable, Sendable {
        let slot: Int
        let serviceIID: Int
    }
    let beforeCount: Int
    let afterCount: Int
    let changed: Bool
    let matchedBefore: Bool
    let matches: [Match]

    init?(before: Data, after: Data, serviceData: Data) {
        guard let id = MasterPairing.identifier(serviceData),
              let initial = RemoteSlots(before), let final = RemoteSlots(after),
              initial.identifierKey == 1, initial.tagKey == 2,
              final.identifierKey == 1, final.tagKey == 2 else { return nil }
        func lookup(_ table: RemoteSlots, in raw: Data) -> [Match] {
            var offset = 1
            var result: [Match] = []
            for (i, slot) in table.slots.enumerated() {
                defer { offset += 6 + slot.identifierLength }
                guard slot.identifierLength == 17 else { continue }
                let text = raw.dropFirst(offset + 4).prefix(17)
                if text.map({ (97...102).contains($0) ? $0 - 32 : $0 }).elementsEqual(id) {
                    result.append(Match(slot: i + 1, serviceIID: slot.tag))
                }
            }
            return result
        }
        beforeCount = initial.slots.filter { $0.identifierLength > 0 }.count
        afterCount = final.slots.filter { $0.identifierLength > 0 }.count
        changed = before != after
        matchedBefore = !lookup(initial, in: before).isEmpty
        matches = lookup(final, in: after)
    }
}

extension MasterPairing {
    /// Single-part type-2 reply, scoped to a small known sequence. An immediate
    /// zero status only acknowledges a request. It cannot establish association.
    static func acknowledgement(_ data: Data, sequence: UInt8) -> UInt32? {
        guard sequence < 128, data.count == 18, GIPEnvelope(data) != nil,
              data.dropFirst(10).starts(with: [2, sequence, 0xc2, 0xce]) else { return nil }
        return data.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// Accept the two table layouts observed on the selected wall switch,
    /// require an unused slot and reject the already-associated discovery ID.
    static func supportsTrial(table: Data, serviceData: Data) -> Bool {
        guard serviceData.count == 6, Set(serviceData) != [0], Set(serviceData) != [255],
              let slots = RemoteSlots(table),
              let comparison = PairingComparison(before: table, after: table, serviceData: serviceData),
              !comparison.matchedBefore, comparison.beforeCount < 2 else { return false }
        return slots.slots.allSatisfy { $0.tag == ($0.identifierLength == 0 ? 0 : 10) }
    }
}
