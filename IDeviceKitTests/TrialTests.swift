import Foundation
import Testing
@testable import IDeviceKit

private final class LocalPeer: GoIPTrialSession {
    var state: GoIPDispatch = [.connected, .initialized]
    var actions: [String] = []
    var fail = false
    enum Fault: Error { case submit }
    func reserveSequence() -> Int64 { actions.append("sequence"); return 42 }
    func beginListening() { actions.append("listen") }
    func submit(_ request: Data) throws {
        actions.append("submit")
        #expect(request.count == 40)
        #expect(GoIPHeader(request)?.sequence == 42)
        #expect(GoIPHeader(request)?.operation == .initiateMasterPairing)
        if fail { throw Fault.submit }
    }
    func endListening() { actions.append("close") }
}
private let ad = Data([2,1,2,3,4,5])
private func message(_ fields: [UInt8]) -> Data {
    Data([0xce,71,73,80,49,0xce,0,0,0,UInt8(10 + fields.count)] + fields)
}

@Test func wallSignalUsesOnlyTheSelectedPairingID() throws {
    let probe = try RemoteSignal(ad)
    let id = Array("02:01:02:03:04:05".utf8)
    #expect(probe.start(sequence: 4) == message([1,4,0xc2,25,0xc4,17] + id))
    #expect(RemoteSignal.stop(sequence: 5) == message([1,5,0xc2,26]))
    #expect(throws: PairingFailure.invalidRemote) { try RemoteSignal(Data()) }
    let header: [UInt8] = [9,1,0xc2,5]
    let radioMatchOnly: [UInt8] = [0x83,7,0xc4,6] + Array(ad) + [8,0xf2,2,0xc4,17] + Array("02:01:02:03:04:06".utf8)
    let selected: [UInt8] = [0x84,1,3,8,0xd0,0xc4,7,0xc4,6,6,5,4,3,2,1,2,0xc4,17] + id
    #expect(try probe.match(in: message(header + [0x91] + radioMatchOnly)) == nil)
    let match = try probe.match(in: message(header + [0x92] + radioMatchOnly + selected))
    #expect(match?.rssi == -60)
    #expect(match?.radio == Data([6,5,4,3,2,1]))
    #expect(try probe.match(in: message(header + [0x90])) == nil)
    var conflict = selected
    conflict[10] = 7
    #expect(throws: PairingFailure.invalidResponse) {
        try probe.match(in: message(header + [0x92] + selected + conflict))
    }
    #expect(throws: PairingFailure.invalidResponse) {
        try probe.match(in: message(header + [0x91,0x82,2,0xc4,17] + id + [2,0xc4,17] + id))
    }
}

@Test func normalRestartRequiresAnExactResponse() throws {
    #expect(PrimaryRestart.frame == message([1,4,0xc2,7]))
    try PrimaryRestart.check(message([2,4,0xc2,0xce,0,0,0,0]))
    #expect(throws: PairingFailure.invalidResponse) { try PrimaryRestart.check(message([2,5,0xc2,0])) }
    #expect(throws: PairingFailure.deviceStatus(.restart, 0x8002)) {
        try PrimaryRestart.check(message([2,4,0xc2,0xcd,128,2]))
    }
}

@Test func listenerPrecedesSubmissionAndWaitsForTheRemote() throws {
    let peer = LocalPeer()
    let trial = GoIPTrial(session: peer)
    try trial.start(serviceData: ad, iid: 10)
    trial.receive(message([2,42,0xc2,0]), elapsed: .milliseconds(10))
    #expect(trial.phase == .awaitingResult)
    #expect(peer.actions == ["sequence","listen","submit"])
    trial.receive(message([9,7,0xc2,6,0xc4,6]+Array(ad)+[0]), elapsed: .seconds(1))
    #expect(trial.phase == .finished(.success))
    #expect(peer.actions == ["sequence","listen","submit","close"])
    #expect(throws: GoIPTrial<LocalPeer>.Failure.alreadyStarted) {
        try trial.start(serviceData: ad, iid: 10)
    }
}

@Test func trialStopsAfterDenialAndIgnoresLateSuccess() throws {
    let peer = LocalPeer()
    let trial = GoIPTrial(session: peer)
    try trial.start(serviceData: ad, iid: 10)
    trial.receive(message([2,42,0xc2,0xce,0,0,0x80,2]), elapsed: .milliseconds(10))
    trial.receive(message([9,7,0xc2,6,0xc4,6]+Array(ad)+[0]), elapsed: .seconds(1))
    #expect(trial.phase == .rejected(0x8002))
    #expect(peer.actions == ["sequence","listen","submit","close"])
}

@Test func blockedSessionAndLocalError() {
    let peer = LocalPeer()
    peer.state = [.connected]
    let trial = GoIPTrial(session: peer)
    #expect(throws: GoIPTrial<LocalPeer>.Failure.notReady) {
        try trial.start(serviceData: ad, iid: 10)
    }
    #expect(peer.actions.isEmpty)
    peer.state.insert(.initialized)
    peer.fail = true
    #expect(throws: LocalPeer.Fault.submit) { try trial.start(serviceData: ad, iid: 10) }
    #expect(trial.phase == nil)
    #expect(peer.actions == ["sequence","listen","submit","close"])
}

@Test func timeoutReleasesListener() throws {
    let peer = LocalPeer()
    let trial = GoIPTrial(session: peer)
    try trial.start(serviceData: ad, iid: 10)
    trial.receive(nil, elapsed: .seconds(90))
    #expect(trial.phase == .timedOut)
    #expect(peer.actions.last == "close")
}

@Test func first8011TriggersReadbackWithoutWaitingForAnotherResult() throws {
    let peer = LocalPeer()
    let trial = GoIPTrial(session: peer)
    try trial.start(serviceData: ad, iid: 10)
    let other = message([9,7,0xc2,6,0xc4,6,8,7,6,5,4,3,0xcd,0x80,0x11])
    let ack = message([2,42,0xc2,0])
    #expect(try trial.pairingReply(ack, remote: ad, elapsed: .zero) == nil)
    let result = try trial.pairingReply(other, remote: ad, elapsed: .seconds(1))
    #expect(result?.result.code == 0x8011 && result?.matchesAdvertisement == false)
    let success = message([9,8,0xc2,6,0xc4,6,8,7,6,5,4,3,0])
    #expect(try trial.pairingReply(success, remote: ad, elapsed: .seconds(9)) == nil)
    #expect(peer.actions == ["sequence","listen","submit","close"])
}

@Test func commandRejectionAndMatchingEventRemainDistinct() throws {
    let trial = GoIPTrial(session: LocalPeer())
    try trial.start(serviceData: ad, iid: 10)
    let denied = message([2,42,0xc2,0xce,0,0,0x80,0x11])
    #expect(throws: PairingFailure.rejected(0x8011)) {
        try trial.pairingReply(denied, remote: ad, elapsed: .seconds(1))
    }
    let other = GoIPTrial(session: LocalPeer())
    try other.start(serviceData: ad, iid: 10)
    let failure = message([9,7,0xc2,6,0xc4,6]+Array(ad)+[0xcd,0x80,0x11])
    #expect(try other.pairingReply(failure, remote: ad, elapsed: .seconds(2))?.result.code == 0x8011)
}
