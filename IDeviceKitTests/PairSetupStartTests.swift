import Foundation
@testable import IDeviceKit
import Testing

private func reply(_ status: UInt8, _ body: [UInt8] = [], operation: UInt8 = 2) -> Data {
    Data([0xce,71,73,80,49,0xce,0,0,0,UInt8(19 + body.count),
          13,1,0xc2,0xce,0,0,status == 0 ? 0 : 0x80,status,operation] + body)
}

@Test func controllerStartIsSeparateFromRemoteCommand() throws {
    let request = PairSetupStart.firstRequest
    let header = try #require(GoIPHeader(request))
    #expect(header.operation == .pairSetupStart)
    #expect(header.sequence == 1)
    #expect(request.count == 15)
    #expect(Array(request.dropFirst(header.bodyOffset)) == [3])
}

@Test func firstControllerTrialMetadata() {
    // Reconstructed from the observed response metadata, not a raw capture.
    let unavailable = reply(0x15)
    #expect(unavailable.count == 19)
    #expect(PairSetupStart.result(unavailable) == .unavailable)
    #expect(PairSetupStart.result(reply(0x18)) == .notInProximity)
    #expect(PairSetupStart.result(reply(2)) == .rejected(GoIPStatus(0x8002)))
    #expect(PairSetupStart.result(unavailable, sequence: 2) == .inconclusive)
    #expect(PairSetupStart.result(reply(0x15, operation: 12)) == .inconclusive)
    var fragment = unavailable
    fragment[12] = 0xc3
    #expect(PairSetupStart.result(fragment) == .inconclusive)
}

@Test func successfulStartRequiresACompleteReply() {
    #expect(PairSetupStart.result(reply(0)) == .inconclusive)
    #expect(PairSetupStart.result(reply(0,[0xc4,1,42])) == .inconclusive)
    #expect(PairSetupStart.result(reply(0,[0xc4,1,42,0xc4,1,43])) == .setupStarted)
}
