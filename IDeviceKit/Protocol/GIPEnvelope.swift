import Foundation

/// Tests a candidate GIP1 envelope against its declared total byte count.
/// No raw payload, device identifier or command is retained.
struct GIPEnvelope: Equatable, Sendable {
    let count: Int
    let bodyLayout: String?
    init?(_ data: Data) {
        guard (10...4096).contains(data.count),
              data.starts(with: [0xce,0x47,0x49,0x50,0x31,0xce]),
              data.dropFirst(6).prefix(4).reduce(0, { $0 << 8 | Int($1) }) == data.count
        else { return nil }
        count = data.count
        bodyLayout = RecordLayout.describe(data.dropFirst(10))
    }
}

/// Summarize only the observed 36-byte response shape. Discard the whole
/// string and large scalars. A colon-separated string may be an identifier.
struct GIPReplyShape: Equatable, Sendable {
    let first, second: UInt8
    let flag: Bool
    let smallNumber: Int?
    let textStyle: String
    init?(_ data: Data) {
        guard data.count == 36, GIPEnvelope(data)?.bodyLayout == "int | int | bool | u32 | str(17)" else { return nil }
        let b = Array(data)
        guard b[10] <= 127, b[11] <= 127, [0xc2,0xc3].contains(b[12]),
              b[13] == 0xce, b[18] == 0xb1 else { return nil }
        first = b[10]
        second = b[11]
        flag = b[12] == 0xc3
        let n = b[14..<18].reduce(0) { ($0 << 8) | Int($1) }
        smallNumber = n <= 255 ? n : nil
        let s = Array(b[19...])
        let pairPattern = s.indices.allSatisfy { j in
            let c = s[j]
            if j % 3 == 2 { return c == 58 || c == 45 }
            return (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c)
        }
        if pairPattern && stride(from:2,to:17,by:3).allSatisfy({s[$0]==s[2]}) {
            let caps = s.contains { (65...70).contains($0) }
            let lower = s.contains { (97...102).contains($0) }
            let style = caps ? (lower ? "mixed" : "upper") : (lower ? "lower" : "digits")
            textStyle = (s[2]==58 ? "colon" : "dash") + " hex " + style
        } else { textStyle = "other" }
    }
}

/// Distinguishes only complete requests observed in the accessory console.
/// Case names describe the observations, not the semantics of the four fields.
enum ObservedGIPRequest: Equatable, Sendable {
    case addressQuery
    case followUp

    init?(_ bytes: Data) {
        guard bytes.count == 14, GIPEnvelope(bytes) != nil else { return nil }
        switch Array(bytes.suffix(4)) {
        case [1, 1, 0xc2, 1]: self = .addressQuery
        case [12, 2, 0xc2, 19]: self = .followUp
        default: return nil
        }
    }
}
