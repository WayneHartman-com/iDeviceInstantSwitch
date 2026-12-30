import Foundation
import Testing
@testable import IDeviceKit

@Test func envelopeMatchesObservedFrameAndRejectsLengthMismatch() throws {
    // Received by the virtual accessory. This test exercises parsing only.
    let sample = Data([0xce,71,73,80,49,0xce,0,0,0,14,1,1,0xc2,1])
    let frame = try #require(GIPEnvelope(sample))
    #expect(frame.count == 14)
    #expect(frame.bodyLayout == "int | int | bool | int")
    #expect(GIPEnvelope(sample.dropLast()) == nil)
    #expect(GIPEnvelope(sample + Data([0])) == nil)
    #expect(GIPEnvelope(sample.dropFirst()) == nil)
    #expect(GIPEnvelope(Data()) == nil)
    #expect(GIPEnvelope(Data([0])+sample) == nil)
}

@Test func syntheticReplyMatchesObservedLayout() throws {
    // Only the types and byte counts were observed. The data below is invented.
    let prefix:[UInt8] = [0xce,71,73,80,49,0xce,0,0,0,36,1,1,0xc3,0xce,0,0,0,0,0xb1]
    let sample = Data(prefix + Array("02:00:00:00:00:03".utf8))
    let frame = try #require(GIPEnvelope(sample))
    #expect(frame.count == 36)
    #expect(frame.bodyLayout == "int | int | bool | u32 | str(17)")
}

@Test func replyShapeDropsStringAndLargeValues() throws {
    let prefix:[UInt8] = [0xce,71,73,80,49,0xce,0,0,0,36,1,1,0xc3,0xce,0,0,0,0,0xb1]
    var sample = Data(prefix + Array("02:AB:00:00:00:03".utf8))
    let result = try #require(GIPReplyShape(sample))
    #expect(result.textStyle == "colon hex upper")
    #expect(result.smallNumber == 0 && result.flag)
    #expect(!String(describing:result).contains("02:AB"))
    sample[16] = 1
    sample[12] = 0xc2
    sample[21] = 45
    let other = try #require(GIPReplyShape(sample))
    #expect(other.textStyle == "other" && other.smallNumber == nil && !other.flag)
    #expect(GIPReplyShape(sample.dropLast()) == nil)
}

@Test func maskedResponseWithObservedFlags() throws {
    let header:[UInt8] = [0xce,71,73,80,49,0xce,0,0,0,36,2,1,0xc2,0xce,0,0,0,0,0xb1]
    let sample = Data(header + Array("02:AB:00:00:00:03".utf8))
    let result = try #require(GIPReplyShape(sample))
    #expect(result.first==2 && result.second==1 && !result.flag && result.smallNumber==0)
    #expect(result.textStyle=="colon hex upper")
}

@Test func distinguishEqualLengthSetupRequests() throws {
    let header = Data([0xce,71,73,80,49,0xce,0,0,0,14])
    let query = header + Data([1,1,0xc2,1])
    let follow = header + Data([12,2,0xc2,19])
    #expect(GIPEnvelope(query)?.bodyLayout == GIPEnvelope(follow)?.bodyLayout)
    #expect(ObservedGIPRequest(query) == .addressQuery)
    #expect(ObservedGIPRequest(follow) == .followUp)
    #expect(ObservedGIPRequest((Data([0]) + follow).dropFirst()) == .followUp)
    for i in follow.indices {
        var bad = follow
        bad[i] ^= 1
        #expect(ObservedGIPRequest(bad) == nil)
    }
    #expect(ObservedGIPRequest(follow.dropLast()) == nil)
    #expect(ObservedGIPRequest(query + follow) == nil)
}

@Test func followUpResponseLayoutOmitsBothBinaryValues() throws {
    // Fictional contents. Only the wire types, tags and lengths are observations.
    let head: [UInt8] = [0xce,71,73,80,49,0xce,0,0,0,75,13,2,0xc2,0xce,0,0,0,0,20,0x82,2,0xc4,17]
    func frame(_ filler: UInt8) -> Data {
        var data = Data(head)
        data.append(Data(repeating: filler, count: 17))
        data.append(contentsOf: [5,0xc4,32])
        data.append(Data(repeating: filler, count: 32))
        return data
    }
    let sample = frame(0xaa)
    let parsed = try #require(GIPEnvelope(sample))
    #expect(parsed.bodyLayout == "int | int | bool | u32 | int | {int:bin(17), int:bin(32)}")
    #expect(parsed == GIPEnvelope(frame(0x55)))
    #expect(GIPReplyShape(sample) == nil)
    #expect(ObservedGIPRequest(sample) == nil)
    #expect(GIPEnvelope(sample.dropLast()) == nil)
}

@Test func nineteenByteResponseLayoutDoesNotAssignMeaningToScalars() throws {
    // Invented values. Only field types and length were recorded from hardware.
    let prefix = Data([0xce,71,73,80,49,0xce,0,0,0,19])
    let a = prefix + Data([71,72,0xc2,0xce,0,0,0,1,73])
    let b = prefix + Data([11,12,0xc3,0xce,7,6,5,4,13])
    let parsed = try #require(GIPEnvelope(a))
    #expect(parsed.count == 19)
    #expect(parsed.bodyLayout == "int | int | bool | u32 | int")
    #expect(GIPEnvelope(b) == parsed)
    #expect(GIPReplyShape(a) == nil)
    #expect(ObservedGIPRequest(a) == nil)
    #expect(GIPEnvelope(a.dropLast()) == nil)
}
