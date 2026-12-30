import Foundation

/// Numeric GoIP reply status and its protocol name. See <doc:ErrorReference>.
public struct GoIPStatus: Equatable, Sendable, CustomStringConvertible {
    /// Original vendor value, including unknown codes.
    public let code: UInt32
    /// Wrap a 32-bit vendor status without changing its value.
    public init(_ code: UInt32) { self.code = code }
    /// True for zero. Command acceptance alone does not prove pairing.
    public var successful: Bool { code == 0 }
    /// Hexadecimal value and symbolic name when known.
    public var description: String {
        String(format: "0x%04X", code) + " " + (Self.labels[code] ?? "UNRECOGNIZED_STATUS")
    }

    // Known GoIP error names.
    private static let labels: [UInt32:String] = [
        0: "SUCCESS", 0x8001: "UNINITIALIZED", 0x8002: "ACCESS_DENIED",
        0x8003: "BUSY", 0x8004: "IO_ERROR", 0x8005: "OS_FAILED",
        0x8006: "OPERATION_FAILED", 0x8007: "BAD_ALLOC", 0x8008: "BAD_MESSAGE",
        0x8009: "UNKNOWN_MESSAGE", 0x800a: "BAD_VALUE_TYPE", 0x800b: "BAD_VALUE_NAME",
        0x800c: "BAD_VALUE", 0x800d: "VALUE_IS_READ_ONLY", 0x800e: "VALUE_IS_WRITE_ONLY",
        0x800f: "BAD_PARAMETER", 0x8010: "BAD_INSTANCE_ID", 0x8011: "PAIRING_ERROR",
        0x8012: "PAIRING_AUTHENTICATION", 0x8013: "PAIRING_MAX_PEERS",
        0x8014: "PAIRING_MAX_TRIES", 0x8015: "PAIRING_UNAVAILABLE",
        0x8016: "PAIRING_BUSY", 0x8017: "PAIRING_IN_PROGRESS",
        0x8018: "PAIRING_NOT_IN_PROXIMITY", 0x801e: "UNKNOWN_COMMAND",
        0x801f: "TIMEOUT", 0x8020: "UNSUPPORTED", 0x8802: "MISMATCHED_PAIRING_IDS",
        0x8803: "TIMED_OUT", 0x8806: "PAIRING_OUT_OF_RANGE"
    ]
}

/// Inspect one exchange on one known connection. Sequence numbers can repeat
/// across connections. No request body, credentials or peer ID are needed.
struct GoIPReplyAudit: Sendable {
    enum Request: String, Sendable {
        case addPairing, initiateMasterPairing
    }
    enum Verdict: Equatable, Sendable {
        case unknown, conflicting, addPairingAccepted, awaitingRemoteResult, failed(GoIPStatus)
    }
    let request: Request
    let sequence: UInt64
    private(set) var verdict: Verdict = .unknown

    init(_ request: Request, sequence: UInt64) {
        self.request = request
        self.sequence = sequence
    }

    /// Match the known, single-part immediate response shapes only. Type 2
    /// does not echo a command, so scope the input to a single transaction.
    @discardableResult
    mutating func observe(_ frame: Data) -> Bool {
        guard let h = GoIPHeader(frame), h.sequence == sequence, !h.multipart,
              h.bodyOffset == frame.count, let code = UInt32(exactly: h.code) else { return false }
        let success: Verdict
        switch (request, h.operation) {
        case (.addPairing, .addPairingResponse): success = .addPairingAccepted
        case (.initiateMasterPairing, .commandReply): success = .awaitingRemoteResult
        default: return false
        }
        let status = GoIPStatus(code)
        let result: Verdict = status.successful ? success : .failed(status)
        verdict = verdict == .unknown || verdict == result ? result : .conflicting
        return true
    }
}

/// Local queue checks for one otherwise
/// valid request. These local states cannot establish permission at the peer.
struct GoIPDispatch: OptionSet, Sendable {
    let rawValue: UInt8
    init(rawValue: UInt8) { self.rawValue = rawValue }
    static let connected = Self(rawValue: 1)
    static let pairing = Self(rawValue: 2)
    static let reconnecting = Self(rawValue: 4)
    static let initialized = Self(rawValue: 8)
    static let processingSend = Self(rawValue: 16)

    enum Decision: Equatable, Sendable {
        case notConnected, queued, eligible
    }

    /// Compare a fresh call with the next scheduler tick under unchanged
    /// conditions, assuming no other request ahead of this one.
    func decision(for request: GoIPReplyAudit.Request) -> Decision {
        guard contains(.connected) else { return .notConnected }
        if request == .addPairing && !contains(.initialized) { return .notConnected }
        guard contains(.initialized),
              isDisjoint(with: [.pairing, .reconnecting, .processingSend]) else { return .queued }
        return .eligible
    }
}

/// Data consumed by an offline comparison. The caller supplies an independently
/// encoded reference and optional responses from one exchange in delivery order.
/// No request, response or identifier is retained in the result.
struct GoIPComparison: Sendable {
    let byteCount: Int
    let matches: Bool
    let phase: GoIPPairingTrace.Phase?

    init?(serviceData: Data, iid: Int64, sequence: Int64, reference: Data,
                 replies: [Data]) {
        let peer = ReferencePeer(sequence: sequence, reference: reference)
        let trial = GoIPTrial(session: peer)
        do { try trial.start(serviceData: serviceData, iid: iid) }
        catch { return nil }
        byteCount = peer.count
        matches = peer.matches
        guard matches else {
            phase = nil
            return
        }
        for reply in replies { trial.receive(reply, elapsed: .zero) }
        phase = trial.phase
    }
}

private final class ReferencePeer: GoIPTrialSession {
    let state: GoIPDispatch = [.connected, .initialized]
    let sequence: Int64
    let reference: Data
    var listening = false
    var matches = false
    var count = 0

    init(sequence: Int64, reference: Data) {
        self.sequence = sequence
        self.reference = reference
    }
    func reserveSequence() -> Int64 { sequence }
    func beginListening() { listening = true }
    func submit(_ request: Data) {
        matches = listening && count == 0 && request == reference
        count = request.count
    }
    func endListening() { listening = false }
}
