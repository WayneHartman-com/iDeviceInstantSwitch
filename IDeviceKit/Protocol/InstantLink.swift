import CryptoKit
import Darwin
import Foundation

/// The key and ID must come from the owner's authenticated HomeKit channel.
struct OwnerBridge: Sendable {
  let id: String
  let key: Data
  static let getID = GoIPWiFi.request
  static let getPublicInfo = Data([0xce, 71, 73, 80, 49, 0xce, 0, 0, 0, 14, 12, 2, 0xc2, 19])
  init(a: Data, b: Data) throws {
    guard case .found = GoIPWiFi.parse(a), let h = GoIPHeader(b),
      h.sequence == 2, h.operation == .getCredentialsResponse, !h.multipart,
      h.code == 0, b.count == 75
    else { throw VerifyError.invalid }
    var body = b.dropFirst(h.bodyOffset)
    guard body.popFirst() == 0x82 else { throw VerifyError.invalid }
    var fields = [UInt8: Data]()
    for _ in 0..<2 {
      guard let k = body.popFirst(), fields[k] == nil, body.popFirst() == 0xc4,
        let n = body.popFirst(), body.count >= Int(n)
      else { throw VerifyError.invalid }
      fields[k] = Data(body.prefix(Int(n)))
      body = body.dropFirst(Int(n))
    }
    guard body.isEmpty, let name = fields[2], name == a.suffix(17),
      let pk = fields[5], pk.count == 32, pk.contains(where: { $0 != 0 })
    else { throw VerifyError.wrongPeer }
    id = String(decoding: name, as: UTF8.self)
    key = pk
  }
  func matches(_ result: GoIPWiFi.Result) -> Bool {
    guard case .found(let peer) = result else { return false }
    let bytes = id.split(separator: ":").compactMap { UInt8($0, radix: 16) }
    return bytes.count == 6 && peer.matches(Data(bytes))
  }
  /// HomeKit mailbox layout from the lab. Peer type GOIP, local controller.
  func registration(_ identity: ControllerIdentity) -> Data {
    var d = Data([0xce, 71, 73, 80, 49, 0xce, 0, 0, 0, 93, 12, 3, 0xc2, 11, 0x84, 2, 0xc4, 36])
    d.append(Data(identity.identifier.utf8))
    d.append(contentsOf: [3, 4, 5, 0xc4, 32])
    d.append(identity.publicKey)
    d.append(contentsOf: [6, 1])
    return d
  }

  enum Action: Sendable {
    case verify
    case remove(RemovalSelection)
    case pair(Data, recheck: RemoteCheck)
    case restart
    #if DEBUG
    case signal(Data)
    #endif
  }
  enum Response: Sendable {
    case done
    case paired(PairingEvent)
    #if DEBUG
    case signal(Int?)
    #endif
  }

  func perform(ip: String, baseline: Data, action: Action,
               beforeWrite: RemoteCheck) async throws -> Response {
    let table = try PeerTable(baseline)
    let link = Wire()
    defer { link.disconnect() }
    let identity = try ControllerIdentity.keychain().identity
    let trust = try identity.trust(switchID: id, enrolledKey: .init(rawRepresentation: key))
    let count = table.occupied.count
    link.snapshot = PrimarySnapshot(
      switchID: id, name: "Selected primary", transport: .wifi, toggleIID: 10,
      supportsMaster: true, updating: false, consistent: true, totalSecondaries: count,
      instantCount: count, instantLimit: 2)
    try link.open(ip)
    let verified = try Verified24.connect(link, trust: trust)
    defer { verified.close() }
    try Task.checkCancellation()
    func scan(_ remote: Data) throws -> RemoteSignal.Match? {
      let probe = try RemoteSignal(remote)
      return try verified.checkSignal(probe, next: { remaining in
        guard remaining > .zero else { throw PairingFailure.timedOut }
        link.deadline = .now + remaining
        return try link.nextFrame { try verified.receiveRecord($0) }
      }, stop: link.send)
    }
    switch action {
    case .verify: return .done
    case .restart:
      try await beforeWrite()
      try Task.checkCancellation()
      link.deadline = .now + .seconds(5)
      try verified.restart()
      while ContinuousClock.now < link.deadline {
        let data: Data
        do { data = try link.nextFrame { try verified.receiveRecord($0) } }
        catch PairingFailure.unreachable { return .done } // Reboot can close TCP before its reply.
        catch PairingFailure.timedOut { return .done } // HomeKit must still verify recovery.
        if GoIPHeader(data)?.type == 9 { continue }
        try PrimaryRestart.check(data)
        return .done
      }
      return .done
    #if DEBUG
    case .signal(let remote):
      try await beforeWrite()
      try Task.checkCancellation()
      return .signal(try scan(remote)?.rssi)
    #endif
    case .remove(let selection):
      try await beforeWrite()
      try Task.checkCancellation()
      link.deadline = .now + .seconds(60)
      let seq = try verified.removeRemote(selection, from: table)
      #if DEBUG
      print("[IDeviceKit] Sent removal once, sequence \(seq), status ID differs from mapping \(selection.pairingID != selection.mapping)")
      #endif
      while ContinuousClock.now < link.deadline {
        let data = try link.nextFrame { try verified.receiveRecord($0) }
        guard let h = GoIPHeader(data) else { throw PairingFailure.invalidResponse }
        if h.type == 9 { continue }
        try RemoveRemote.check(data, sequence: seq)
        #if DEBUG
        print("[IDeviceKit] Removal acknowledged, checking both HomeKit lists")
        #endif
        return .done
      }
      throw PairingFailure.timedOut
    case .pair(let remote, let recheck):
      guard MasterPairing.supportsTrial(table: baseline, serviceData: remote) else {
        throw PairingFailure.staleTable
      }
      let trial = GoIPTrial(session: verified)
      try await beforeWrite()
      try Task.checkCancellation()
      var radio: Data?
      if count == 1 {
        guard let match = try scan(remote) else { throw PairingFailure.signalMissing }
        guard let address = MasterPairing.identifier(match.radio),
              !table.occupied.contains(address) else { throw PairingFailure.staleTable }
        radio = match.radio
        try await recheck()
        try Task.checkCancellation()
      }
      let start = ContinuousClock.now
      link.deadline = start + .seconds(90)
      try trial.start(serviceData: remote, iid: 10)
      #if DEBUG
      print("[IDeviceKit] Sent command 24, sequence \(link.counter), IID 10, \(count)/2 slots occupied")
      #endif
      while ContinuousClock.now < link.deadline {
        try Task.checkCancellation()
        let data = try link.nextFrame { try verified.receiveRecord($0) }
        let elapsed = start.duration(to: .now)
        #if DEBUG
        if let h = GoIPHeader(data) {
          print("[IDeviceKit] +\(elapsed) family \(h.type), sequence \(h.sequence), status/subtype \(h.code), \(data.count) bytes")
        }
        #endif
        if let event = try trial.pairingReply(data, remote: remote, radio: radio, elapsed: elapsed) {
          #if DEBUG
          if let h = GoIPHeader(data) {
            let token = data.dropFirst(h.bodyOffset + 2).prefix(6)
            let kind = event.matchesRadio ? "radio" : event.matchesAdvertisement ? "advertisement" :
              token.allSatisfy({ $0 == 0 }) ? "zero" :
              MasterPairing.identifier(Data(token)) == Data(id.utf8) ? "wall" : "other"
            print("[IDeviceKit] Result 0x\(String(event.result.code, radix: 16)), token \(kind)")
          }
          #endif
          return .paired(event)
        }
      }
      throw PairingFailure.noConfirmation
    }
  }
}

/// Synchronous, bounded framing on one worker task. A record can contain part of
/// a frame or several frames. Preserve unused bytes across reads on this link.
private final class Wire: GoIPLink {

  var fd: Int32 = -1
  var state: GoIPDispatch = []
  var primary: PrimarySnapshot?
  var snapshot: PrimarySnapshot?
  var deadline = ContinuousClock.now + .seconds(12)
  var counter: Int64 = 0
  var pending = Data()
  func open(_ ip: String) throws {
    guard GoIPWiFi.localIP(ip) != nil else { throw PairingFailure.unreachable }
    fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw PairingFailure.unreachable }
    var yes: Int32 = 1
    var timeout: timeval = .init(tv_sec: 8, tv_usec: 0)
    guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4) == 0,
      setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    else { throw PairingFailure.unreachable }
    var a = sockaddr_in()
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = GoIPWiFi.port.bigEndian
    guard inet_pton(AF_INET, ip, &a.sin_addr) == 1 else { throw PairingFailure.unreachable }
    let r = withUnsafePointer(to: &a) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard r == 0 else { throw PairingFailure.unreachable }
    state = [.connected]
  }
  func sequence() throws -> Int64 {
    counter += 1
    return counter
  }
  func send(_ d: Data) throws {
    try d.withUnsafeBytes { p in
      var done = 0
      while done < p.count {
        let n = Darwin.send(fd, p.baseAddress!.advanced(by: done), p.count - done, 0)
        guard n > 0 else { throw PairingFailure.unreachable }
        done += n
      }
    }
  }
  func read(_ count: Int) throws -> Data {
    var d = Data(count: count)
    try d.withUnsafeMutableBytes { p in
      var done = 0
      while done < count {
        var f = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let c = ContinuousClock.now.duration(to: deadline).components
        let ms = Int32(c.seconds * 1000 + c.attoseconds / 1_000_000_000_000_000)
        guard ms > 0, Darwin.poll(&f, 1, ms) > 0 else { throw PairingFailure.timedOut }
        let n = Darwin.recv(fd, p.baseAddress!.advanced(by: done), count - done, 0)
        guard n > 0 else { throw PairingFailure.unreachable }
        done += n
      }
    }
    return d
  }
  func verifyExchange(_ frame: Data) throws -> Data {
    try send(frame)
    let hdr = try read(10)
    let len = hdr.suffix(4).reduce(0) { $0 * 256 + Int($1) }
    guard hdr.prefix(6) == frame.prefix(6), (14...4096).contains(len) else { throw PairingFailure.invalidResponse }
    let data = hdr + (try read(len - 10))
    return data
  }
  func nextFrame(_ decode: (Data) throws -> Data) throws -> Data {
    while true {
      if pending.count >= 10 {
        let len = pending.dropFirst(6).prefix(4).reduce(0) { $0 * 256 + Int($1) }
        guard (14...4096).contains(len) else { throw PairingFailure.invalidResponse }
        if pending.count >= len {
          let d = Data(pending.prefix(len))
          pending = Data(pending.dropFirst(len))
          guard GIPEnvelope(d) != nil else { throw PairingFailure.invalidResponse }
          return d
        }
      }
      let sz = try read(2)
      let n = Int(sz[0]) + Int(sz[1]) * 256
      guard (1...1024).contains(n) else { throw PairingFailure.invalidResponse }
      pending += try decode(sz + read(n + 16))
    }
  }
  func initialize(_ records: GoIPRecords) throws {
    var query = OwnerBridge.getID
    query[11] = UInt8(try sequence())
    try send(records.encode(query))
    let reply = try nextFrame(records.decode)
    guard let h = GoIPHeader(reply), h.sequence == UInt64(counter), h.operation == .commandReply,
      h.code == 0, reply.count == 36, reply[18] == 0xb1, let snapshot,
      reply.suffix(17) == Data(snapshot.switchID.utf8)
    else { throw PairingFailure.identityMismatch }
    primary = snapshot
    state.insert(.initialized)
  }
  func listen() throws {
    // TCP buffers incoming messages until nextFrame consumes them.
    guard fd >= 0, state.contains(.initialized) else { throw VerifyError.notReady }
  }
  func writeRecord(_ bytes: Data) throws {
    try Task.checkCancellation()
    try send(bytes)
  }
  func stopListening() {}
  func disconnect() {
    if fd >= 0 {
      Darwin.close(fd)
      fd = -1
    }
    state = []
    primary = nil
  }
}
