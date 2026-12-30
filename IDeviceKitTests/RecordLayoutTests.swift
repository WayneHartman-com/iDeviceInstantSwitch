import Foundation
import Testing
@testable import IDeviceKit

@Test func layoutsAreRedacted() {
    let data = Data([0x92,0x81,0xa3,97,98,99,0xcd,0xff,0xff,0xc4,2,1,2])
    #expect(RecordLayout.describe(data) == "[{str(3):u16}, bin(2)]")
    #expect(RecordLayout.describe(Data([0x91,0x0a])) == "[int]")
    #expect(RecordLayout.describe(Data([0xce,1,2,3,4,0xc2,0x90])) == "u32 | bool | []")
}
@Test func layoutsRejectMalformedAndOversizedData() {
    for item: [UInt8] in [[],[0x81,0],[0xc1],[0xce,0],[0x91],[0xa1,0xff],
                          [0xdb,255,255,255,255],[0xdf,1,1,1,1],[0xc4,2,0]] {
        #expect(RecordLayout.describe(Data(item)) == nil)
    }
    #expect(RecordLayout.describe(Data(repeating:0x91,count:13) + Data([1])) == nil)
    #expect(RecordLayout.describe(Data(repeating:1,count:129)) == nil)
    #expect(RecordLayout.describe(Data(repeating:0,count:4097)) == nil)
}

@Test func slotLayoutRequiresExactStructure() throws {
    let first = Array("AB:CD:EF:01:23:45".utf8)
    func example(_ a: [UInt8], _ b: [UInt8]) -> Data {
        var out = Data([0x92])
        for value in [a,b] {
            out.append(contentsOf:[0x82,4,0xc4,UInt8(value.count)])
            out.append(contentsOf:value)
            out.append(contentsOf:[5,2])
        }
        return out
    }
    for (a,b) in [(first,first),(first,[]),([],first),([],[])] {
        let sample = example(a,b)
        let layout = try #require(RemoteSlots(sample))
        #expect(layout.identifierKey == 4 && layout.tagKey == 5)
        #expect(layout.slots.map(\.identifierLength) == [a.count,b.count])
        #expect(!layout.description.contains("AB:CD"))
        #expect(RemoteSlots(sample.dropLast()) == nil)
    }
    var bad = example(first,[])
    bad[5] = 0
    #expect(RemoteSlots(bad) == nil)
    bad = example([],[])
    bad[8] = 8
    #expect(RemoteSlots(bad) == nil)
    bad[4] = 17
    #expect(RemoteSlots(bad) == nil)
}

@Test func simulatedSlotsExplainRecordedChanges() throws {
    // Synthetic test inputs only. No hardware writes.
    let empty: [UInt8] = [0x82,1,0xc4,0,2,0]
    func table(_ id: String) -> Data {
        let slot = id.isEmpty ? empty : [0x82,1,0xc4,17] + Array(id.utf8) + [2,10]
        return Data([0x92] + slot + empty)
    }
    let before = table("01:23:45:67:89:AB")
    let gap = table("")
    let after = table("FE:DC:BA:98:76:54")
    let paired = try #require(RemoteSlots(before))
    #expect(paired.description == "{1:bin(17), 2:10}, {1:bin(0), 2:0}")
    #expect(RemoteSlots(gap)?.slots.map(\.tag) == [0,0])
    #expect(before.count == 30 && gap.count == 13 && after.count == 30)
    func changes(_ a: Data, _ b: Data) -> [Int] {
        zip(a,b).enumerated().compactMap { index, pair in pair.0 == pair.1 ? nil : index }
    }
    #expect(changes(before,gap) == Array(4...12))
    #expect(changes(gap,after) == Array(4...12))
    #expect(changes(before,after) == [5,6,8,9,11,12,14,15,17,18,20,21])
}
