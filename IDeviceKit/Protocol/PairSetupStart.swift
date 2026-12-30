import Foundation

/// The initial request for controller setup.
/// A response to this request never means an Instant Switch is associated.
enum PairSetupStart {
    enum Result: Equatable, Sendable {
        case inconclusive
        case unavailable
        case notInProximity
        case rejected(GoIPStatus)
        case setupStarted
    }

    /// Initial sequence for the single-attempt experiment. Contains no remote ID.
    static let firstRequest = Data([0xce,71,73,80,49,0xce,0,0,0,15,12,1,0xc2,1,3])

    /// Inspect only response metadata. The type 13 status precedes the subtype.
    /// A successful reply must include both binary fields.
    static func result(_ reply: Data, sequence: UInt64 = 1) -> Result {
        guard let h = GoIPHeader(reply), h.operation == .pairSetupStartResponse,
              h.sequence == sequence, !h.multipart, let status = UInt32(exactly: h.code)
        else { return .inconclusive }
        if status == 0 {
            guard let shape = RecordLayout.describe(Data(reply.dropFirst(h.bodyOffset))),
                  shape.range(of: #"^bin\([1-9][0-9]*\) \| bin\([1-9][0-9]*\)$"#,
                              options: .regularExpression) != nil else { return .inconclusive }
            return .setupStarted
        }
        guard h.bodyOffset == reply.count else { return .inconclusive }
        switch status {
        case 0x8015: return .unavailable
        case 0x8018: return .notInProximity
        default: return .rejected(GoIPStatus(status))
        }
    }
}
