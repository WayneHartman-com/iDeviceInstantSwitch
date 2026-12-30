import CryptoKit
import Foundation

/// One controller previously accepted by one accessory. IDs are exact UTF-8
/// bytes. Do not construct a trust record from a key received during Verify.
struct GoIPTrust {
  let controller: Data
  let signer: Curve25519.Signing.PrivateKey
  let accessory: Data
  let pin: Curve25519.Signing.PublicKey

  init(
    controllerID: String, signingKey: Curve25519.Signing.PrivateKey,
    switchID: String, trustedKey: Curve25519.Signing.PublicKey
  ) throws {
    controller = Data(controllerID.utf8)
    accessory = Data(switchID.utf8)
    guard (1...128).contains(controller.count), (1...128).contains(accessory.count)
    else { throw VerifyError.invalid }
    signer = signingKey
    pin = trustedKey
  }
}

enum VerifyError: Error, Equatable {
  case missingTrust, invalid
  case denied(UInt64)
  case wrongPeer, badSignature, closed, notReady
}

/// Caller serializes this link on one connection and owns framing, deadlines,
/// service initialization and sequence allocation. No enrollment fallback.
protocol GoIPLink: AnyObject {
  var state: GoIPDispatch { get }
  var primary: PrimarySnapshot? { get }
  func sequence() throws -> Int64
  func verifyExchange(_ frame: Data) throws -> Data
  func initialize(_ records: GoIPRecords) throws
  func listen() throws
  func writeRecord(_ bytes: Data) throws
  func stopListening()
  func disconnect()
}

private func binary(_ data: Data) throws -> Data {
  guard data.count < 256 else { throw VerifyError.invalid }
  return Data([0xc4, UInt8(data.count)]) + data
}

private func takeBin(_ input: inout Data) throws -> Data {
  guard input.popFirst() == 0xc4, let length = input.popFirst(),
    input.count >= Int(length)
  else { throw VerifyError.invalid }
  defer { input.removeFirst(Int(length)) }
  return Data(input.prefix(Int(length)))
}

private func derive(_ secret: SharedSecret, _ salt: String, _ info: String) -> SymmetricKey {
  secret.hkdfDerivedSymmetricKey(
    using: SHA512.self, salt: Data(salt.utf8),
    sharedInfo: Data(info.utf8), outputByteCount: 32)
}

private func seal(_ body: Data, _ key: SymmetricKey, _ nonce: Data, _ aad: Data = Data()) throws
  -> Data
{
  let box = try ChaChaPoly.seal(body, using: key, nonce: .init(data: nonce), authenticating: aad)
  return box.ciphertext + box.tag
}

private func openBox(_ data: Data, _ key: SymmetricKey, _ nonce: Data, _ aad: Data = Data()) throws
  -> Data
{
  guard data.count >= 16 else { throw VerifyError.invalid }
  let box = try ChaChaPoly.SealedBox(
    nonce: .init(data: nonce), ciphertext: data.dropLast(16),
    tag: data.suffix(16))
  return try ChaChaPoly.open(box, using: key, authenticating: aad)
}

/// One connection, one pair of counters. Shared with service initialization.
/// Discard the connection after a failed write or failed authentication.
final class GoIPRecords {
  private let writeKey, readKey: SymmetricKey
  private var tx: UInt64 = 0, rx: UInt64 = 0
  fileprivate var valid = true
  fileprivate init(_ secret: SharedSecret) {
    writeKey = derive(secret, "Control-Salt", "Control-Write-Encryption-Key")
    readKey = derive(secret, "Control-Salt", "Control-Read-Encryption-Key")
  }
  private func nonce(_ value: UInt64) -> Data {
    withUnsafeBytes(of: value.littleEndian) { Data(repeating: 0, count: 4) + Data($0) }
  }
  func encode(_ body: Data) throws -> Data {
    guard valid, tx < .max else { throw VerifyError.closed }
    guard (1...1024).contains(body.count) else { throw VerifyError.invalid }
    let size = withUnsafeBytes(of: UInt16(body.count).littleEndian) { Data($0) }
    let output = try seal(body, writeKey, nonce(tx), size)
    tx += 1
    return size + output
  }
  func decode(_ record: Data) throws -> Data {
    guard valid, rx < .max else { throw VerifyError.closed }
    valid = false
    let size = Data(record.prefix(2))
    guard (19...1042).contains(record.count),
      Int(size[0]) + Int(size[1]) * 256 == record.count - 18
    else { throw VerifyError.invalid }
    let body = try openBox(Data(record.dropFirst(2)), readKey, nonce(rx), size)
    rx += 1
    valid = true
    return body
  }
}

/// Verify a configured controller once, then reuse this connection until closed.
/// Each instance performs one operation. The transport reassembles incoming frames.
final class Verified24: GoIPTrialSession {
  private let link: any GoIPLink
  private let records: GoIPRecords
  private var listening = false
  private var sent = false
  private var reserved: Int64?
  private let verifiedID: Data
  let connectionID = UUID()
  private var reservedPrimary: PrimarySnapshot?
  var currentPrimary: PrimarySnapshot? {
    guard !closed, records.valid, !sent, let primary = link.primary,
      Data(primary.switchID.utf8) == verifiedID
    else { return nil }
    return primary
  }
  private var closed = false
  private init(_ link: any GoIPLink, _ records: GoIPRecords, peer: Data) {
    self.verifiedID = peer
    self.link = link
    self.records = records
  }

  static func connect(_ link: any GoIPLink, trust: GoIPTrust?) throws -> Verified24 {
    guard let trust else { throw VerifyError.missingTrust }
    func exchange(_ op: UInt8, _ payload: Data) throws -> Data {
      let seq = try link.sequence()
      guard seq >= 0 else { throw VerifyError.invalid }
      var request = Data([0xce, 71, 73, 80, 49, 0xce, 0, 0, 0, 0, 12])
      MasterPairing.appendUnsigned(UInt64(seq), to: &request)
      request.append(contentsOf: [0xc2, op])
      request.append(try binary(payload))
      request[8] = UInt8(request.count >> 8)
      request[9] = UInt8(truncatingIfNeeded: request.count)
      let reply = try link.verifyExchange(request)
      guard let h = GoIPHeader(reply), h.type == 13, !h.multipart,
        h.sequence == UInt64(seq), h.replyOperation == UInt64(op) + 1
      else { throw VerifyError.invalid }
      guard h.code == 0 else { throw VerifyError.denied(h.code) }
      return Data(reply.dropFirst(h.bodyOffset))
    }
    do {
      let ephemeral = Curve25519.KeyAgreement.PrivateKey()
      let client = ephemeral.publicKey.rawRepresentation
      var start = try exchange(7, client)
      let peer = try takeBin(&start)
      let encrypted = try takeBin(&start)
      guard start.isEmpty else { throw VerifyError.invalid }
      let secret = try ephemeral.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: peer))
      let key = derive(secret, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info")
      let prefix = Data(repeating: 0, count: 4)
      var reply = try openBox(encrypted, key, prefix + Data("PV-Msg02".utf8))
      let peerID = try takeBin(&reply)
      let proof = try takeBin(&reply)
      guard reply.isEmpty, peerID == trust.accessory else { throw VerifyError.wrongPeer }
      let challenge = try binary(peer) + binary(peerID) + binary(client)
      guard trust.pin.isValidSignature(proof, for: challenge) else {
        throw VerifyError.badSignature
      }
      let local = try binary(client) + binary(trust.controller) + binary(peer)
      let proofData = try binary(trust.controller) + binary(trust.signer.signature(for: local))
      let finish = try seal(proofData, key, prefix + Data("PV-Msg03".utf8))
      guard try exchange(9, finish).isEmpty else { throw VerifyError.invalid }
      let records = GoIPRecords(secret)
      try link.initialize(records)
      guard records.valid, link.state.decision(for: .initiateMasterPairing) == .eligible
      else { throw VerifyError.notReady }
      return Verified24(link, records, peer: peerID)
    } catch {
      link.disconnect()
      throw error
    }
  }

  var state: GoIPDispatch { closed || !records.valid ? [] : link.state }
  func reserveSequence() throws -> Int64 {
    guard !closed, reserved == nil, !sent else { throw VerifyError.closed }
    guard let primary = currentPrimary else { throw VerifyError.wrongPeer }
    if let reason = primary.block(state: state) { throw reason }
    reservedPrimary = primary
    let sequence = try link.sequence()
    reserved = sequence
    return sequence
  }
  func beginListening() throws {
    guard !closed, !listening, !sent, reserved != nil else { throw VerifyError.notReady }
    try link.listen()
    listening = true
  }
  func submit(_ request: Data) throws {
    guard !sent, listening, let reserved, reserved >= 0,
      state.decision(for: .initiateMasterPairing) == .eligible,
      let h = GoIPHeader(request), h.operation == .initiateMasterPairing,
      h.sequence == UInt64(reserved), !h.multipart
    else { throw VerifyError.notReady }
    guard let bound = reservedPrimary, currentPrimary == bound,
      bound.block(state: state) == nil
    else { throw PrimarySnapshot.Block.changed }
    // Recheck the service instance even if a caller bypasses the chooser.
    let body = request.dropFirst(h.bodyOffset)
    var suffix = Data([1])
    MasterPairing.appendUnsigned(UInt64(bound.toggleIID), to: &suffix)
    suffix.append(contentsOf: [8, 0xd0, 0x81])
    guard body.count == 21 + suffix.count, body.starts(with: [0x83, 2, 0xc4, 17]),
      body.dropFirst(21).elementsEqual(suffix)
    else { throw VerifyError.invalid }
    sent = true
    do { try link.writeRecord(records.encode(request)) } catch {
      close()
      throw error
    }
  }
  func receiveRecord(_ record: Data) throws -> Data {
    guard listening, sent, !closed else { throw VerifyError.notReady }
    do { return try records.decode(record) } catch {
      close()
      throw error
    }
  }
  /// Keep the verified channel for command 24 only after a confirmed scan stop.
  func checkSignal(_ probe: RemoteSignal, next: (Duration) throws -> Data,
                   stop: (Data) throws -> Void) throws -> RemoteSignal.Match? {
    let seq = try reserveSequence()
    guard let startID = UInt64(exactly: seq) else { throw VerifyError.invalid }
    try beginListening()
    defer { endListening() }
    guard currentPrimary == reservedPrimary else { throw VerifyError.wrongPeer }
    sent = true
    try link.writeRecord(records.encode(probe.start(sequence: startID)))
    let deadline = ContinuousClock.now + .seconds(12)
    var acknowledged = false
    var signal: RemoteSignal.Match?
    func observe(_ frame: Data) throws {
      guard let value = try probe.match(in: frame) else { return }
      if let signal, signal.radio != value.radio { throw PairingFailure.invalidResponse }
      signal = value
    }
    var failure: Error?
    do {
      while !acknowledged || signal == nil {
        try Task.checkCancellation()
        let frame = try next(ContinuousClock.now.duration(to: deadline))
        guard let h = GoIPHeader(frame) else { throw PairingFailure.invalidResponse }
        if h.type == 9 {
          if h.code == 5 { try observe(frame) }
          continue
        }
        guard h.operation == .commandReply, !h.multipart, h.sequence == startID else {
          throw PairingFailure.invalidResponse
        }
        guard h.code == 0 else { throw PairingFailure.rejected(h.code) }
        acknowledged = true
      }
    } catch PairingFailure.timedOut where acknowledged {
      // A quiet scan is inconclusive. Stop it before allowing another operation.
    } catch PairingFailure.rejected(let status) {
      // A denied start must never stop a scan belonging to another client.
      throw PairingFailure.rejected(status)
    } catch {
      failure = error
    }
    let stopID = try link.sequence()
    guard let end = UInt64(exactly: stopID) else { throw VerifyError.invalid }
    try stop(records.encode(RemoteSignal.stop(sequence: end)))
    let until = ContinuousClock.now + .seconds(4)
    while true {
      let frame = try next(ContinuousClock.now.duration(to: until))
      guard let h = GoIPHeader(frame) else { throw PairingFailure.invalidResponse }
      if h.type == 9 {
        if h.code == 5 { try observe(frame) }
        continue
      }
      if h.operation == .commandReply && h.sequence == startID { continue }
      guard h.operation == .commandReply, !h.multipart, h.sequence == end else {
        throw PairingFailure.invalidResponse
      }
      guard h.code == 0 else { throw PairingFailure.rejected(h.code) }
      if let failure { throw failure }
      sent = false
      reserved = nil
      reservedPrimary = nil
      return signal
    }
  }
  func endListening() {
    if listening {
      listening = false
      link.stopListening()
    }
  }
  func close() {
    guard !closed else { return }
    closed = true
    records.valid = false
    endListening()
    link.disconnect()
  }
  deinit { close() }
}

/// Normal reboot on a fresh verified connection, after encrypted Get ID.
enum PrimaryRestart {
  static let frame = Data([0xce, 71, 73, 80, 49, 0xce, 0, 0, 0, 14, 1, 4, 0xc2, 7])

  static func check(_ data: Data) throws {
    guard let h = GoIPHeader(data), h.operation == .commandReply, h.sequence == 4,
          !h.multipart, h.bodyOffset == data.count else { throw PairingFailure.invalidResponse }
    guard h.code == 0 else { throw PairingFailure.deviceStatus(.restart, h.code) }
  }
}

extension Verified24 {
  func restart() throws {
    guard let primary = currentPrimary, primary.totalSecondaries == 1, primary.instantCount == 1,
          primary.toggleIID == 10, primary.transport == .wifi,
          try reserveSequence() == 4 else { throw VerifyError.notReady }
    try beginListening()
    guard currentPrimary == primary else { throw VerifyError.wrongPeer }
    sent = true
    try link.writeRecord(records.encode(PrimaryRestart.frame))
  }
}

/// The removal request uses the status pairing ID as a single
/// binary argument. This is distinct from removing a controller (operation 13).
enum RemoveRemote {
  static func frame(_ selection: RemovalSelection, sequence: Int64, table: PeerTable) throws -> Data {
    guard sequence >= 0, selection.pairingID.count == 17,
          table.occupied.count == 2, table.occupied.contains(selection.mapping),
          selection.mapping == selection.pairingID || table.occupied.contains(selection.survivorID) else {
      throw PairingFailure.staleTable
    }
    var request = Data([0xce, 71, 73, 80, 49, 0xce, 0, 0, 0, 0, 12])
    MasterPairing.appendUnsigned(UInt64(sequence), to: &request)
    request.append(contentsOf: [0xc2, 21, 0xc4, 17])
    request.append(selection.pairingID)
    request[9] = UInt8(request.count)
    return request
  }
  static func check(_ data: Data, sequence: UInt64) throws {
    guard let h = GoIPHeader(data), h.type == 13, h.sequence == sequence, !h.multipart,
      h.replyOperation == 22, h.bodyOffset == data.count
    else { throw PairingFailure.invalidResponse }
    guard h.code == 0 else { throw PairingFailure.rejected(h.code) }
  }
}

extension Verified24 {
  func removeRemote(_ selection: RemovalSelection, from table: PeerTable) throws -> UInt64 {
    guard let primary = currentPrimary, primary.totalSecondaries == 2, primary.instantCount == 2,
      primary.toggleIID == 10, primary.consistent, !primary.updating, primary.supportsMaster,
      primary.transport == .wifi, reserved == nil, !listening,
      state.decision(for: .initiateMasterPairing) == .eligible
    else { throw VerifyError.notReady }
    let seq = try link.sequence()
    let request = try RemoveRemote.frame(selection, sequence: seq, table: table)
    try link.listen()
    listening = true
    guard currentPrimary == primary, state.decision(for: .initiateMasterPairing) == .eligible else {
      close()
      throw VerifyError.notReady
    }
    sent = true
    do { try link.writeRecord(records.encode(request)) } catch {
      close()
      throw error
    }
    return UInt64(seq)
  }
}
