import CryptoKit
import Foundation
import Testing

@testable import IDeviceKit

@Test func ownerChannelBinding() throws {
  let name = Data("02:00:00:10:20:30".utf8)
  let key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
  let a = Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 36, 2, 1, 194, 206, 0, 0, 0, 0, 177]) + name
  let head = Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 75, 13, 2, 194, 206, 0, 0, 0, 0, 20, 130])
  let f = Data([2, 196, 17]) + name
  let g = Data([5, 196, 32]) + key
  let bridge = try OwnerBridge(a: a, b: head + f + g)
  #expect(bridge.matches(GoIPWiFi.parse(a)))
  #expect(try OwnerBridge(a: a, b: head + g + f).matches(GoIPWiFi.parse(a)))
  var other = a
  other[35] = 49
  #expect(!bridge.matches(GoIPWiFi.parse(other)))
  #expect(throws: VerifyError.wrongPeer) { try OwnerBridge(a: other, b: head + f + g) }
  #expect(throws: VerifyError.invalid) { try OwnerBridge(a: a, b: head + g) }
  var denied = head
  denied[17] = 2
  #expect(throws: VerifyError.invalid) { try OwnerBridge(a: a, b: denied + f + g) }
  var store: Data?
  let local = try ControllerIdentity.load(create: true, read: { store }, insert: { store = $0 })
    .identity
  let frame = bridge.registration(local)
  #expect(GoIPHeader(frame)?.operation == .addPairing)
  #expect(frame.count == 93)
  #expect(frame[14..<18] == Data([132, 2, 196, 36]))
  #expect(frame[18..<54] == Data(local.identifier.utf8))
  #expect(frame[54..<59] == Data([3, 4, 5, 196, 32]))
  #expect(frame[59..<91] == local.publicKey)
  #expect(frame.suffix(2) == Data([6, 1]))
}
