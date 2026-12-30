import Foundation
import Testing
@testable import IDeviceKit

@Test func directWiFiGetID() throws {
    #expect(GoIPWiFi.port == 0xc358)
    let header = try #require(GoIPHeader(GoIPWiFi.request))
    #expect(header.operation == .getID && header.sequence == 1)
    let body = Data([206,71,73,80,49,206,0,0,0,36,2,1,194,206,0,0,0,0,177])
    var example = body + Data("02:03:04:05:06:07".utf8)
    guard case .found(let identity) = GoIPWiFi.parse(example) else {
        Issue.record("Get ID parse failed")
        return
    }
    #expect(identity.matches(Data([2,3,4,5,6,7,0])))
    #expect(!identity.matches(Data([2,3,4,5,6,8])))
    #expect(!identity.matches(Data([2,3,4])))
    #expect(GoIPWiFi.classifySetup(example) == .invalidReply)
    example[11] = 2
    #expect(GoIPWiFi.parse(example) == .invalidReply)
    #expect(GoIPWiFi.parse(body) == .invalidReply)
    #expect(GoIPWiFi.parse(body + Data("ZZ:03:04:05:06:07".utf8)) == .invalidReply)
}

@Test func wifiControllerStartDoesNotAssumeTrust() {
    var reply = Data([206,71,73,80,49,206,0,0,0,19,13,1,194,206,0,0,128,21,2])
    #expect(GoIPWiFi.classifySetup(reply) == .rejected(0x8015))
    reply[17] = 24
    #expect(GoIPWiFi.classifySetup(reply) == .rejected(0x8018))
    reply[16] = 0
    reply[17] = 0
    #expect(GoIPWiFi.classifySetup(reply) == .invalidReply)
    reply[9] = 25
    reply.append(contentsOf:[196,1,8,196,1,9])
    #expect(GoIPWiFi.classifySetup(reply) == .setupStarted)
    reply[11] = 2
    #expect(GoIPWiFi.classifySetup(reply) == .invalidReply)
}

@Test func singlePrivateEndpoint() {
    #expect(GoIPWiFi.localIP("10.12.1.10") != nil)
    #expect(GoIPWiFi.localIP("172.16.1.2") != nil)
    #expect(GoIPWiFi.localIP("127.0.0.1") == nil)
    #expect(GoIPWiFi.localIP("192.0.2.42") == nil)
    #expect(GoIPWiFi.localIP("224.0.0.1") == nil)
}
