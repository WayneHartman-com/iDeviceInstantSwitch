import Foundation
import Testing
@testable import IDeviceKit

private let fictional = Data([2, 0, 0, 0, 0, 1])
private func packet(_ fields: [UInt8]) -> Data {
    Data([0xce,71,73,80,49,0xce,0,0,0,UInt8(10 + fields.count)] + fields)
}
private func trial(_ n: Int64 = 1) throws -> GoIPPairingTrace {
    let request = try #require(MasterPairing.candidate(serviceData: fictional, serviceIID: 10, sequence: n))
    return try #require(GoIPPairingTrace(request: request, serviceData: fictional, serviceIID: 10))
}
private func event(_ id: Data = fictional) -> Data {
    packet([9,7,0xc2,6,0xc4,6] + Array(id) + [0])
}

@Test func distinguishStartupFromRemoteCommands() {
    #expect(GoIPHeader(packet([1,1,0xc2,1]))?.operation == .getID)
    #expect(GoIPHeader(packet([12,2,0xc2,19]))?.operation == .getCredentials)
    let c = packet([12,3,0xc2,11])
    #expect(GoIPHeader(c)?.operation == .addPairing)
    #expect(GoIPPairingTrace(request: c, serviceData: fictional, serviceIID: 10) == nil)
    #expect(GoIPHeader(packet([12,4,0xc2,21]))?.operation == .removeSecondary)
    #expect(GoIPHeader(packet([1,5,0xc2,24]))?.operation == .initiateMasterPairing)
    #expect(GoIPHeader(packet([12,5,0xc2,24]))?.operation == .unknown)
}

@Test func denialEndsTrialEvenIfLateResultArrives() throws {
    var t = try trial()
    t.observe(packet([2,1,0xc2,0xce,0,0,0x80,2]), elapsed: .milliseconds(30))
    #expect(t.phase == .rejected(0x8002))
    t.observe(event(), elapsed: .seconds(1))
    t.observe(nil, elapsed: .seconds(92))
    #expect(t.phase == .rejected(0x8002))
}

@Test func matchSequenceAndRemoteIndependently() throws {
    var t = try trial(257)
    t.observe(packet([2,1,0xc2,0]), elapsed: .milliseconds(5))
    #expect(t.phase == .pending)
    t.observe(packet([2,0xcd,1,1,0xc2,0xce,0,0,0,0]), elapsed: .milliseconds(10))
    #expect(t.phase == .awaitingResult)
    t.observe(event(Data(repeating: 3,count: 6)), elapsed: .seconds(1))
    #expect(t.phase == .awaitingResult)
    t.observe(event(), elapsed: .seconds(2))
    #expect(t.phase == .finished(.success))
}

@Test func earlyResultAndTimeout() throws {
    var early = try trial()
    early.observe(event(), elapsed: .milliseconds(2))
    #expect(early.phase == .finished(.success))
    var expired = try trial()
    expired.observe(nil, elapsed: .seconds(90))
    expired.observe(event(), elapsed: .seconds(91))
    #expect(expired.phase == .timedOut)
}

@Test func malformedAndMultipartAreInconclusive() throws {
    var t = try trial()
    t.observe(packet([2,1,0xc3,0]), elapsed: .seconds(1))
    t.observe(packet([2,1,0xc2,0,0]), elapsed: .seconds(2))
    t.observe(event(), elapsed: .seconds(1))
    #expect(t.phase == .pending)
    for fragment in [[1,1,0xc2],[1,1,0xc2,0xce,0],[1,1,0,24],[1,1,0xc2,24,0x81]] as [[UInt8]] {
        #expect(GoIPHeader(packet(fragment)) == nil)
    }
}

@Test func pairingRepliesKeepStatusDistinctFromOperation() throws {
    // Only metadata from the recorded response. Synthetic zero-filled data.
    let fields: [UInt8] = [13,2,0xc2,0xce,0,0,0,0,20,0x82,2,0xc4,17]
    let body = fields + [UInt8](repeating: 0, count: 17) + [5,0xc4,32] + [UInt8](repeating: 0, count: 32)
    let b = packet(body)
    #expect(b.count == 75)
    let header = try #require(GoIPHeader(b))
    #expect(header.operation == .getCredentialsResponse)
    #expect(header.sequence == 2 && header.code == 0 && header.replyOperation == 20)
    #expect(header.bodyOffset == 19)
    // Deliberately synthetic. The 19-byte observed reply's status was never logged.
    let failure = packet([13,3,0xc2,0xce,0,0,0x80,2,12])
    let reply = try #require(GoIPHeader(failure))
    #expect(reply.operation == .addPairingResponse && reply.code == 0x8002)
    var trace = try trial(3)
    trace.observe(failure, elapsed: .milliseconds(15))
    #expect(trace.phase == .pending)
    #expect(GoIPHeader(packet([13,3,0xc2,0xce,0,0,0,0]))?.operation == .pairingReply)
    #expect(GoIPHeader(packet([12,3,0xc2,99]))?.operation == .unknown)
}

@Test func sameSizeSameShapeDifferentStatus() {
    let ok = packet([13,3,0xc2,0xce,0,0,0,0,12])
    let no = packet([13,3,0xc2,0xce,0,0,0x80,2,12])
    #expect(ok.count == 19 && no.count == 19)
    #expect(GIPEnvelope(ok)?.bodyLayout == GIPEnvelope(no)?.bodyLayout)
    var c = GoIPReplyAudit(.addPairing, sequence: 3)
    #expect(c.verdict == .unknown)
    #expect(c.observe(ok) == true)
    #expect(c.observe(ok) == true)
    #expect(c.verdict == .addPairingAccepted)
    #expect(c.observe(no) == true)
    #expect(c.verdict == .conflicting)
    c.observe(ok)
    #expect(c.verdict == .conflicting)
    var refusal = GoIPReplyAudit(.addPairing, sequence: 3)
    refusal.observe(no)
    #expect(refusal.verdict == .failed(GoIPStatus(0x8002)))
}

@Test func missingStatusOrMismatchedReplyCannotResolveC() {
    var audit = GoIPReplyAudit(.addPairing, sequence: 3)
    for row: [UInt8] in [[2,3,0xc2,0], [13,3,0xc2,0], [13,3,0xc3,0,12],
                        [13,3,0xc2,0,20], [13,1,0xc2,0,12], [13,3,0xc2,0,12,1],
                        [13,3,0xc2,0xcf,0,0,0,1,0,0,0,0,12]] {
        #expect(audit.observe(packet(row)) == false)
    }
    #expect(audit.verdict == .unknown)
}

@Test func acknowledgedAndRejectedAreSeparateFromRemoteResult() {
    var a = GoIPReplyAudit(.initiateMasterPairing, sequence: 1)
    #expect(a.observe(event()) == false)
    #expect(a.observe(packet([2,1,0xc2,0])) == true)
    #expect(a.verdict == .awaitingRemoteResult)
    var b = GoIPReplyAudit(.initiateMasterPairing, sequence: 1)
    #expect(b.observe(packet([2,1,0xc2,0xce,0,0,0x80,2])) == true)
    #expect(b.verdict == .failed(GoIPStatus(0x8002)))
    #expect(GoIPStatus(0x8002).description == "0x8002 ACCESS_DENIED")
    #expect(GoIPStatus(0x8018).description == "0x8018 PAIRING_NOT_IN_PROXIMITY")
    #expect(GoIPStatus(0xdeadbeef).description == "0xDEADBEEF UNRECOGNIZED_STATUS")
    #expect(!GoIPStatus(0xdeadbeef).successful)
}

@Test func checksBeforeEnqueueAndBeforeDispatch() {
    let idle: GoIPDispatch = []
    let connected: GoIPDispatch = [.connected]
    #expect(idle.decision(for: .initiateMasterPairing) == .notConnected)
    #expect(connected.decision(for: .addPairing) == .notConnected)
    #expect(connected.decision(for: .initiateMasterPairing) == .queued)
    let ready: GoIPDispatch = [.connected, .initialized]
    for op: GoIPReplyAudit.Request in [.addPairing, .initiateMasterPairing] {
        #expect(ready.decision(for: op) == .eligible)
        for flag: GoIPDispatch in [.pairing, .processingSend, .reconnecting] {
            #expect(ready.union(flag).decision(for: op) == .queued)
        }
    }
}

@Test func mismatchCannotAdvanceToAnObservedSuccess() throws {
    let cmp = try #require(GoIPComparison(serviceData: fictional, iid: 10, sequence: 1,
                                         reference: Data(), replies: [event()]))
    #expect(!cmp.matches)
    #expect(cmp.byteCount == 40)
    #expect(cmp.phase == nil)
}
