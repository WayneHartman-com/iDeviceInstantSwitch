import Foundation

/// A GoIP message header, independent of network transport. Never retains the
/// body. A header classifies an operation without validating its arguments.
struct GoIPHeader: Equatable, Sendable {
    enum Operation: String, Sendable {
        case pairSetupStart, pairSetupStartResponse
        case getID, getCredentials, getCredentialsResponse, addPairing, addPairingResponse, pairingReply, removeSecondary, initiateMasterPairing
        case startBLEScan, stopBLEScan, commandReply, masterPairingResult, unknown
    }
    let type: UInt64
    let sequence: UInt64
    let multipart: Bool
    let code: UInt64
    let bodyOffset: Int
    /// Type 13 has a status word before its optional pairing operation.
    let replyOperation: UInt64?
    var operation: Operation {
        switch (type, code) {
        case (1, 1): .getID
        case (1, 24): .initiateMasterPairing
        case (1, 25): .startBLEScan
        case (1, 26): .stopBLEScan
        case (2, _): .commandReply
        case (9, 6): .masterPairingResult
        case (12, 1): .pairSetupStart
        case (12, 11): .addPairing
        case (12, 19): .getCredentials
        case (12, 21): .removeSecondary
        case (13, _) where replyOperation == 2: .pairSetupStartResponse
        case (13, _) where replyOperation == 20: .getCredentialsResponse
        case (13, _) where replyOperation == 12: .addPairingResponse
        case (13, _): .pairingReply
        default: .unknown
        }
    }
    init?(_ data: Data) {
        guard let frame = GIPEnvelope(data), frame.bodyLayout != nil else { return nil }
        var bytes = data.dropFirst(10)
        func number() -> UInt64? {
            guard let tag = bytes.popFirst() else { return nil }
            if tag < 128 { return UInt64(tag) }
            guard (0xcc...0xcf).contains(tag) else { return nil }
            let width = 1 << Int(tag - 0xcc)
            guard bytes.count >= width else { return nil }
            let value = bytes.prefix(width).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            bytes = bytes.dropFirst(width)
            return value
        }
        guard let kind = number(), let seq = number(), let flag = bytes.popFirst(),
              flag == 0xc2 || flag == 0xc3, let operationCode = number() else { return nil }
        type = kind
        sequence = seq
        multipart = flag == 0xc3
        code = operationCode
        if kind == 13 && !bytes.isEmpty {
            guard let op = number() else { return nil }
            replyOperation = op
        } else { replyOperation = nil }
        bodyOffset = data.count - bytes.count
    }
}

/// Offline reducer for a single primary's event stream, with no I/O.
/// The caller scopes the stream to one primary and supplies monotonic elapsed time.
/// Never initiates controller setup, retries a denied command or removes a peer.
struct GoIPPairingTrace: Sendable {
    enum Phase: Equatable, Sendable {
        case pending, awaitingResult, rejected(UInt32)
        case finished(MasterPairing.Outcome), timedOut
    }
    private(set) var phase: Phase = .pending
    private let sequence: UInt64
    private var lastTime: Duration = .zero

    /// This trace tracks only the new-remote operation. Other workflows, including
    /// the similarly named AddPairing operation, cannot start it.
    init?(request: Data, serviceData: Data, serviceIID: Int64) {
        guard let header = GoIPHeader(request), header.operation == .initiateMasterPairing,
              let seq = Int64(exactly: header.sequence),
              request == MasterPairing.candidate(serviceData: serviceData, serviceIID: serviceIID, sequence: seq)
        else { return nil }
        sequence = header.sequence
        remote = Data(serviceData.prefix(6))
    }
    private var remote: Data

    /// Start listening before sending. A result can arrive before the immediate
    /// reply, and the first terminal event wins.
    mutating func observe(_ data: Data?, elapsed: Duration) {
        guard phase == .pending || phase == .awaitingResult, elapsed >= lastTime else { return }
        lastTime = elapsed
        if elapsed >= .seconds(90) {
            finish(.timedOut)
            return
        }
        guard let data, let header = GoIPHeader(data), !header.multipart else { return }
        switch header.operation {
        case .commandReply:
            guard phase == .pending, header.sequence == sequence,
                  header.bodyOffset == data.count, let status = UInt32(exactly: header.code)
            else { return }
            if status == 0 { phase = .awaitingResult }
            else { finish(.rejected(status)) }
        case .masterPairingResult:
            if let result = MasterPairing.notification(data, matching: remote) {
                finish(.finished(result))
            }
        default: break
        }
    }
    private mutating func finish(_ terminal: Phase) {
        phase = terminal
        remote.removeAll()
    }
}
