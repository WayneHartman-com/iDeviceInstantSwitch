import Foundation
import Testing
@testable import IDeviceKit

private let sampleFF1D = Data([2, 0x0a, 0x10, 0x80, 0xfe, 0xff])

@Test func pairingIDUsesFirstSixServiceBytesInOrder() {
    let expected = Data("02:0A:10:80:FE:FF".utf8)
    #expect(MasterPairing.identifier(sampleFF1D) == expected)
    #expect(MasterPairing.identifier(sampleFF1D + Data([1])) == expected)
    for count in 0..<6 {
        #expect(!MasterPairing.hasDiscoveryID(sampleFF1D.prefix(count)))
        #expect(MasterPairing.identifier(sampleFF1D.prefix(count)) == nil)
    }
}

@Test func syntheticMasterPairingFrame() throws {
    let frame = try #require(MasterPairing.candidate(serviceData: sampleFF1D, serviceIID: 10, sequence: 1))
    var expected = Data([0xce,71,73,80,49,0xce,0,0,0,40,1,1,0xc2,24,0x83,2,0xc4,17])
    expected.append(Data("02:0A:10:80:FE:FF".utf8))
    expected.append(contentsOf: [1,10,8,0xd0,0x81])
    #expect(frame == expected)
    #expect(GIPEnvelope(frame)?.bodyLayout == "int | int | bool | int | {int:bin(17), int:int, int:i8}")
    #expect(ObservedGIPRequest(frame) == nil)
}

@Test func masterPairingOptionalIIDAndIntegerBoundaries() throws {
    let frame = try #require(MasterPairing.candidate(serviceData: sampleFF1D, serviceIID: nil, sequence: 127))
    #expect(GIPEnvelope(frame)?.count == 38)
    #expect(frame[14] == 0x82)
    for (n, length) in [(128,42),(255,42),(256,44),(65535,44),(65536,48),(4294967296,56)] {
        let packet = try #require(MasterPairing.candidate(serviceData: sampleFF1D, serviceIID: Int64(n), sequence: Int64(n)))
        #expect(GIPEnvelope(packet)?.count == length)
        #expect(GIPEnvelope(packet)?.bodyLayout != nil)
    }
    #expect(MasterPairing.candidate(serviceData: Data(), serviceIID: 10, sequence: 1) == nil)
    #expect(MasterPairing.candidate(serviceData: sampleFF1D, serviceIID: 0, sequence: 1) == nil)
    #expect(MasterPairing.candidate(serviceData: sampleFF1D, serviceIID: 10, sequence: -1) == nil)
}

@Test func resultCodesStayDistinct() {
    typealias Result = MasterPairing.Outcome
    #expect(Result(result: 0) == .success)
    #expect(Result(result: 0x8013) == .full)
    #expect(Result(result: 0x8015) == .unavailable)
    #expect(Result(result: 0x8018) == .proximity)
    #expect(Result(result: 0x8806) == .other(0x8806))
}

@Test func matchOnlyCompleteNotificationsForTheSelectedRemote() {
    let header = Data([0xce,71,73,80,49,0xce,0,0,0,25,9,1,0xc2,6,0xc4,6])
    let frame = header + sampleFF1D + Data([0xcd,0x80,0x15])
    func parse(_ data: Data) -> MasterPairing.Outcome? {
        MasterPairing.notification(data, matching: sampleFF1D)
    }
    #expect(parse(frame) == .unavailable)
    #expect(MasterPairing.notification(frame, matching: Data(repeating: 0, count: 6)) == nil)
    var success = frame.dropLast(3) + Data([0])
    success[9] = 23
    #expect(parse(success) == .success)
    for index in [9,10,12,13,14,15,16] {
        var damaged = frame
        damaged[index] ^= 1
        #expect(parse(damaged) == nil)
    }
    for i in 10..<frame.count {
        var truncated = Data(frame.prefix(i))
        truncated[9] = UInt8(i)
        #expect(parse(truncated) == nil)
    }
    var extra = frame + Data([0])
    extra[9] = 26
    #expect(parse(extra) == nil)
}

private func slotMap(_ text: String = "", _ iid: UInt8 = 0) -> Data {
    Data([0x82,1,0xc4,UInt8(text.utf8.count)]) + Data(text.utf8) + Data([2,iid])
}

@Test func compareBothSlotsAndMixedCase() throws {
    let empty = Data([0x92]) + slotMap() + slotMap()
    let paired = Data([0x92]) + slotMap("02:00:00:00:00:AA",9) + slotMap("02:0a:10:80:FE:ff",10)
    let report = try #require(PairingComparison(before: empty, after: paired, serviceData: sampleFF1D))
    #expect(report.changed && !report.matchedBefore)
    #expect(report.beforeCount == 0 && report.afterCount == 2)
    #expect(report.matches == [.init(slot: 2, serviceIID: 10)])
    let same = try #require(PairingComparison(before: paired, after: paired, serviceData: sampleFF1D))
    #expect(!same.changed && same.matchedBefore)
    let different = try #require(PairingComparison(before: empty, after: paired, serviceData: Data(repeating: 0, count: 6)))
    #expect(different.matches.isEmpty && different.changed)
}

@Test func comparisonRequiresValidTablesAndFreshBytes() {
    let empty = Data([0x92]) + slotMap() + slotMap()
    var bad = empty
    bad[2] = 3
    #expect(PairingComparison(before: empty, after: empty, serviceData: Data()) == nil)
    #expect(PairingComparison(before: bad, after: empty, serviceData: sampleFF1D) == nil)
    #expect(PairingComparison(before: empty, after: empty.dropLast(), serviceData: sampleFF1D) == nil)
}

@Test func liveTrialShapeMatchesFirstSlotOnlyWithCurrentID() throws {
    // Synthetic values reproduce the empty-to-one transition seen on IDEV0008.
    let empty = Data([0x92]) + slotMap() + slotMap()
    let paired = Data([0x92]) + slotMap("02:0A:10:80:FE:FF", 10) + slotMap()
    let match = try #require(PairingComparison(before: empty, after: paired, serviceData: sampleFF1D))
    #expect(match.beforeCount == 0 && match.afterCount == 1)
    #expect(match.changed && !match.matchedBefore)
    #expect(match.matches == [.init(slot: 1, serviceIID: 10)])
    var stale = sampleFF1D
    stale[5] ^= 1
    let miss = try #require(PairingComparison(before: empty, after: paired, serviceData: stale))
    #expect(miss.changed && miss.matches.isEmpty)
}

@Test func trialRequiresFreeSlotAndDifferentIdentifier() {
    let match = slotMap("02:0A:10:80:FE:FF", 10)
    let old = slotMap("02:AA:BB:00:EE:FF", 10)
    func accepts(_ first: Data, _ second: Data, _ id: Data = sampleFF1D) -> Bool {
        MasterPairing.supportsTrial(table: Data([0x92]) + first + second, serviceData: id)
    }
    #expect(accepts(old, slotMap()))
    #expect(accepts(slotMap(), slotMap()))
    #expect(!accepts(match, slotMap()))
    #expect(!accepts(old, old))
    #expect(!accepts(slotMap("", 10), slotMap()))
    #expect(!accepts(old, slotMap(), Data(repeating: 0, count: 6)))
    #expect(!accepts(old, slotMap(), Data(repeating: 255, count: 6)))
    #expect(!accepts(old, slotMap(), Data(sampleFF1D.prefix(5))))
}

@Test func immediateReplyMustMatchSequenceAndShape() {
    let header = Data([0xce,71,73,80,49,0xce,0,0,0,18,2,1,0xc2,0xce])
    let ok = header + Data([0,0,0,0])
    #expect(MasterPairing.acknowledgement(ok, sequence: 1) == 0)
    #expect(MasterPairing.acknowledgement(ok, sequence: 2) == nil)
    #expect(MasterPairing.acknowledgement(header + Data([0,0,0x80,0x15]), sequence: 1) == 0x8015)
    #expect(MasterPairing.acknowledgement(ok.dropLast(), sequence: 1) == nil)
    #expect(MasterPairing.notification(ok, matching: sampleFF1D) == nil)
}

@Test func command24AccessDeniedIsNotAPairingResult() {
    // Reconstructed from the observed type, sequence and status. No hardware IDs.
    let denied = Data([0xce,71,73,80,49,0xce,0,0,0,18,2,1,0xc2,0xce,0,0,0x80,2])
    #expect(MasterPairing.acknowledgement(denied, sequence: 1) == 0x8002)
    #expect(MasterPairing.notification(denied, matching: sampleFF1D) == nil)
}
