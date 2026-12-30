import Foundation

/// Bounded structural check for a MessagePack stream. Compatibility alone
/// doesn't establish the encoding. Values never appear in the description.
enum RecordLayout {
    static func describe(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 4096 else { return nil }
        var parser = Reader(bytes: Array(data))
        var nodes: [String] = []
        while parser.offset < data.count {
            guard let node = parser.node(0) else { return nil }
            nodes.append(node)
        }
        return nodes.joined(separator: " | ")
    }

    struct Reader {
        let bytes: [UInt8]
        var offset = 0
        var remaining = 128
        mutating func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard n >= 0, n <= bytes.count - offset else { return nil }
            defer { offset += n }
            return bytes[offset..<(offset+n)]
        }
        mutating func size(_ n: Int) -> Int? {
            take(n)?.reduce(0) { ($0 << 8) | Int($1) }
        }
        mutating func sequence(_ count: Int, _ depth: Int, map: Bool = false) -> String? {
            guard count <= remaining else { return nil }
            var parts = [String]()
            for _ in 0..<count {
                guard var part = node(depth+1) else { return nil }
                if map {
                    guard let value = node(depth+1) else { return nil }
                    part += ":" + value
                }
                parts.append(part)
            }
            return (map ? "{" : "[") + parts.joined(separator: ", ") + (map ? "}" : "]")
        }
        mutating func string(_ n: Int) -> String? {
            guard let data = take(n), String(bytes: data, encoding: .utf8) != nil else { return nil }
            return "str(\(n))"
        }
        mutating func node(_ depth: Int) -> String? {
            guard depth <= 12, remaining > 0, let tag = take(1)?.first else { return nil }
            remaining -= 1
            let t = Int(tag)
            switch t {
            case 0...127, 224...255: return "int"
            case 128...143: return sequence(t & 15, depth, map: true)
            case 144...159: return sequence(t & 15, depth)
            case 160...191: return string(t & 31)
            case 192: return "nil"
            case 194,195: return "bool"
            case 196...198:
                guard let n = size(1 << (t-196)), take(n) != nil else { return nil }
                return "bin(\(n))"
            case 202,203:
                let n = t == 202 ? 4 : 8
                return take(n) == nil ? nil : "f\(8*n)"
            case 204...211:
                let n = 1 << ((t-204) % 4)
                return take(n) == nil ? nil : (t < 208 ? "u" : "i") + String(n*8)
            case 217...219:
                guard let n = size(1 << (t-217)) else { return nil }
                return string(n)
            case 220...223:
                guard let n = size(t.isMultiple(of: 2) ? 2 : 4) else { return nil }
                return sequence(n, depth, map: t >= 222)
            default: return nil // reserved byte or unsupported extension
            }
        }
    }
}

extension RecordLayout.Reader {
    mutating func collectionCount(_ base: Int, _ wide: Int) throws -> Int {
        guard let tag = size(1) else { throw PairingFailure.invalidResponse }
        if (base...base+15).contains(tag) { return tag - base }
        guard tag == wide || tag == wide + 1, let n = size(tag == wide ? 2 : 4), n <= 128
        else { throw PairingFailure.invalidResponse }
        return n
    }

    mutating func integer() -> Int? {
        guard let tag = size(1) else { return nil }
        if tag < 128 { return tag }
        if tag >= 224 { return tag - 256 }
        guard (204...211).contains(tag) else { return nil }
        let width = 1 << ((tag - 204) % 4)
        guard let bytes = take(width), let first = bytes.first else { return nil }
        let initial = tag >= 208 && first >= 128 ? -1 : 0
        return bytes.reduce(initial) { ($0 << 8) | Int($1) }
    }
}

/// Validate only the specific two-entry layout observed on IDEV0008.
/// Mask the identifiers, preserving the two small field numbers and slot tags.
struct RemoteSlots: Equatable, Sendable {
    struct Slot: Equatable, Sendable {
        let identifierLength: Int
        let tag: Int
    }
    let identifierKey: Int
    let tagKey: Int
    let slots: [Slot]
    var description: String {
        slots.map { "{\(identifierKey):bin(\($0.identifierLength)), \(tagKey):\($0.tag)}" }
            .joined(separator: ", ")
    }

    init?(_ data: Data) {
        guard [13,30,47].contains(data.count), data.first == 0x92 else { return nil }
        let bytes = Array(data)
        var offset = 1
        var result = [Slot]()
        var keys: (Int,Int)?
        for _ in 0..<2 {
            guard offset + 6 <= bytes.count, bytes[offset] == 0x82,
                  bytes[offset+1] < 128, bytes[offset+2] == 0xc4 else { return nil }
            let n = Int(bytes[offset+3])
            guard n == 0 || n == 17, offset + n + 6 <= bytes.count else { return nil }
            if n == 17 {
                for j in 0..<17 {
                    let b = bytes[offset+4+j]
                    let hex = (48...57).contains(b) || (65...70).contains(b) || (97...102).contains(b)
                    guard j % 3 == 2 ? b == 58 : hex else { return nil }
                }
            }
            let x = Int(bytes[offset+1]), y = Int(bytes[offset+4+n]), tag = Int(bytes[offset+5+n])
            guard x != y, y < 128, tag < 128 else { return nil }
            if let keys, keys != (x,y) { return nil }
            keys = (x,y)
            result.append(Slot(identifierLength:n, tag:tag))
            offset += n + 6
        }
        guard offset == bytes.count, let keys else { return nil }
        identifierKey = keys.0
        tagKey = keys.1
        slots = result
    }
}
