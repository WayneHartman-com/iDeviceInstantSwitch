import Foundation
import Testing
import CryptoKit
@testable import IDeviceKit

@Test func controllerReloadAndPin() throws {
    var record: Data?
    let a = try ControllerIdentity.load(create:true,read:{record},insert:{record=$0})
    let b = try ControllerIdentity.load(create:false,read:{record},insert:{_ in Issue.record("Unwanted replacement")})
    #expect(a.created && !b.created)
    #expect(a.identity.identifier == b.identity.identifier)
    #expect(a.identity.publicKey == b.identity.publicKey)
    try b.identity.selfCheck()
    let known = Curve25519.Signing.PrivateKey().publicKey
    let trust = try b.identity.trust(switchID:"lab-accessory",enrolledKey:known)
    #expect(trust.pin.rawRepresentation == known.rawRepresentation)
    #expect(trust.signer.publicKey.rawRepresentation == a.identity.publicKey)
    #expect(!String(describing:b.identity).contains(b.identity.identifier))
}

@Test func controllerNoSilentReplacement() throws {
    let refuse: (Data) throws -> Void = { _ in Issue.record("Unexpected write") }
    #expect(throws:ControllerIdentity.Failure.missing) {
        try ControllerIdentity.load(create:false,read:{nil},insert:refuse)
    }
    #expect(throws:ControllerIdentity.Failure.unavailable(-1)) {
        try ControllerIdentity.load(create:true,read:{throw ControllerIdentity.Failure.unavailable(-1)},insert:refuse)
    }
    #expect(throws:ControllerIdentity.Failure.corrupt) {
        try ControllerIdentity.load(create:true,read:{Data([1,2])},insert:refuse)
    }
    var winner: Data?
    let old = try ControllerIdentity.load(create:true,read:{winner},insert:{winner=$0})
    var first = true
    let resolved = try ControllerIdentity.load(create:true,read:{
        if first { first = false; return nil }
        return winner
    },insert:{_ in throw ControllerIdentity.Failure.duplicate})
    #expect(!resolved.created)
    #expect(resolved.identity.publicKey == old.identity.publicKey)
}
