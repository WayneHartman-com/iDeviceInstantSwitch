import Foundation

/// A single, already authorized controller connection to one selected primary.
/// A conformer owns the transport, session and sequence allocation. Its listener
/// must buffer early results, exclude stale events and release itself on close.
/// Verified24 supplies this interface over an authenticated GoIPLink.
protocol GoIPTrialSession {
    var state: GoIPDispatch { get }
    mutating func reserveSequence() throws -> Int64
    mutating func beginListening() throws
    mutating func submit(_ request: Data) throws
    mutating func endListening()
}

/// One submission at most. The caller serializes callbacks, supplies elapsed
/// time from submission and ticks at the deadline even if no reply arrived.
/// The session must remain bound to the same primary for this trial.
final class GoIPTrial<Session: GoIPTrialSession> {
    enum Failure: Error, Equatable {
        case alreadyStarted, notReady, invalidInput
    }

    private var session: Session
    private var trace: GoIPPairingTrace?
    private var listening = false
    private var attempted = false
    var phase: GoIPPairingTrace.Phase? { trace?.phase }

    init(session: Session) { self.session = session }

    func start(serviceData: Data, iid: Int64) throws {
        guard !attempted else { throw Failure.alreadyStarted }
        guard session.state.decision(for: .initiateMasterPairing) == .eligible
        else { throw Failure.notReady }
        guard iid > 0, MasterPairing.hasDiscoveryID(serviceData) else { throw Failure.invalidInput }
        let seq = try session.reserveSequence()
        guard let request = MasterPairing.candidate(serviceData: serviceData, serviceIID: iid, sequence: seq),
              let model = GoIPPairingTrace(request: request, serviceData: serviceData, serviceIID: iid)
        else { throw Failure.invalidInput }
        attempted = true
        try session.beginListening()
        listening = true
        trace = model
        do {
            try session.submit(request)
        } catch {
            cancel()
            throw error
        }
    }

    func receive(_ data: Data?, elapsed: Duration) {
        guard listening else { return }
        trace?.observe(data, elapsed: elapsed)
        switch phase {
        case .pending, .awaitingResult: break
        default: close()
        }
    }

    /// Accept the first result regardless of token. An independent peer table
    /// read confirms whether the selected remote actually paired.
    func pairingReply(_ data: Data, remote: Data, radio: Data? = nil, elapsed: Duration) throws -> PairingEvent? {
        guard listening else { return nil }
        if let event = PairingEvent(data, remote: remote, radio: radio) {
            close()
            return event
        }
        receive(data, elapsed: elapsed)
        if case .rejected(let code) = phase { throw PairingFailure.rejected(UInt64(code)) }
        return nil
    }

    func cancel() {
        close()
        trace = nil
    }

    private func close() {
        guard listening else { return }
        listening = false
        session.endListening()
    }
    deinit { close() }
}
