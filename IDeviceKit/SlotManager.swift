import Foundation

/// The slot is the actual one-based position from the last accessory read.
/// A change to an existing entry is reported even if the firmware did it itself.
public struct PairingReceipt: Sendable, Equatable {
  /// One-based position in the independent HomeKit readback.
  public let slot: Int
  /// True when no association or removal was necessary.
  public let wasAlreadyPaired: Bool
  /// Previous position of a peer explicitly removed by this call, if any.
  public let removedSlot: Int?
  /// True when firmware dropped an incumbent outside the requested removal.
  public let previousEntryChangedByDevice: Bool
  /// The owner should test any previously paired remotes after this operation.
  public var existingPairingChanged: Bool { previousEntryChangedByDevice || removedSlot != nil }
  /// Optional asynchronous report. Readback can succeed after a lost report.
  public let event: PairingEvent?
}

/// A diagnostic notification. Only the peer table confirms the requested association.
public struct PairingEvent: Sendable, Equatable {
  /// Decoded status from family 9, subtype 6.
  public let result: MasterPairing.Outcome
  /// Whether the event token equals the advertised ID. A mismatch occurs even on working devices.
  public let matchesAdvertisement: Bool
  /// The same connection reported this address for the selected discovery ID.
  let matchesRadio: Bool
  init?(_ data: Data, remote: Data, radio: Data? = nil) {
    guard let h = GoIPHeader(data), h.operation == .masterPairingResult, !h.multipart else {
      return nil
    }
    let body = data.dropFirst(h.bodyOffset)
    guard body.starts(with: [0xc4, 6]), body.count >= 9 else { return nil }
    let token = Data(body.dropFirst(2).prefix(6))
    guard let value = MasterPairing.notification(data, matching: token) else { return nil }
    result = value
    matchesAdvertisement = token == remote.prefix(6)
    matchesRadio = token == radio
  }
}

struct PeerTable: Equatable, Sendable {
  let raw: Data
  let slots: [Data?]
  var occupied: [Data] { slots.compactMap { $0 } }
  init(_ data: Data) throws {
    guard let parsed = RemoteSlots(data), parsed.identifierKey == 1, parsed.tagKey == 2 else {
      throw PairingFailure.invalidTable
    }
    var offset = 1
    var rows = [Data?]()
    for entry in parsed.slots {
      guard entry.tag == (entry.identifierLength == 0 ? 0 : 10) else {
        throw PairingFailure.invalidTable
      }
      defer { offset += 6 + entry.identifierLength }
      if entry.identifierLength == 0 {
        rows.append(nil)
        continue
      }
      let bytes = data.dropFirst(offset + 4).prefix(17)
      let id = Data(String(decoding: bytes, as: UTF8.self).uppercased().utf8)
      guard !rows.contains(id), id != Data("00:00:00:00:00:00".utf8),
        id != Data("FF:FF:FF:FF:FF:FF".utf8)
      else { throw PairingFailure.invalidTable }
      rows.append(id)
    }
    raw = data
    slots = rows
  }
}

typealias RemoteCheck = @MainActor @Sendable () async throws -> Void

/// This adapter must bind all reads and writes to one authenticated primary.
/// No generic unpair API is exposed by the manager.
@MainActor
protocol PairingTarget: AnyObject, Sendable {
  var historyScope: String { get }
  func readTable() async throws -> Data
  func verifiedPeers() async -> Set<Data>
  func replacementStatuses() async -> [Data: ReplacementChoice.Status]
  func remove(_ selection: RemovalSelection, from table: Data, beforeWrite: @escaping RemoteCheck) async throws
  func associate(_ remote: Data, with table: Data, beforeWrite: @escaping RemoteCheck) async throws -> PairingEvent?
}

/// Remote removal uses the pairing ID from the status list (303 key 9).
/// The toggle mapping (304 key 1) can hold a different ID for the same row.
struct RemovalSelection: Equatable, Sendable {
  let mapping: Data
  let pairingID: Data
  let survivorID: Data

  init(mapping: Data, table: PeerTable, statusIDs: Set<Data>) throws {
    let saved = Set(table.occupied)
    guard saved.count == 2, saved.contains(mapping), statusIDs.count == 2,
          !saved.isDisjoint(with: statusIDs) else { throw PairingFailure.inconsistentRemotes }
    // An exact match anchors the other row. Never assume array order or use
    // reachability to select which peer to remove.
    let candidates = statusIDs.contains(mapping) ? Set([mapping]) : statusIDs.subtracting(saved)
    guard candidates.count == 1, let peer = candidates.first,
          let other = statusIDs.first(where: { $0 != peer })
    else { throw PairingFailure.inconsistentRemotes }
    self.mapping = mapping
    pairingID = peer
    survivorID = other
  }

  var statusIDs: Set<Data> { [pairingID, survivorID] }
}

/// A saved remote on a full switch. Valid only for the reviewed table,
/// wall switch and incoming advertisement. Slot numbers are one-based.
public struct ReplacementChoice: Identifiable, Equatable, Sendable {
  public var id: Int { slot }
  public let slot: Int
  /// Last three bytes of the saved pairing ID, not the portable's printed name.
  public let savedIDSuffix: String
  /// Status record used by the removal command. A different suffix is shown for review.
  public var pairingIDSuffix: String { String(decoding: selection.pairingID.suffix(8), as: UTF8.self) }
  public let status: Status
  public enum Status: Sendable { case verified, unreachable, unknown }
  fileprivate let scope: String
  fileprivate let table: Data
  fileprivate let incoming: Data
  fileprivate let selection: RemovalSelection
}

/// A read-only snapshot. No advertisement, controller command or replacement choice is needed.
public struct RemoteSlotReport: Sendable {
  public struct Row: Sendable, Identifiable {
    public let id: Int
    public let savedIDSuffix: String?
    public let status: ReplacementChoice.Status
  }
  public let rows: [Row]
  public let liveCount: Int
  public let verifiedCount: Int
  public let listsAgree: Bool

  init(table: PeerTable, statuses: [Data: ReplacementChoice.Status]) {
    rows = table.slots.enumerated().map { index, peer in
      Row(id: index + 1, savedIDSuffix: peer.map { String(decoding: $0.suffix(8), as: UTF8.self) },
          status: peer.flatMap { statuses[$0] } ?? .unknown)
    }
    liveCount = statuses.count
    verifiedCount = statuses.values.filter { $0 == .verified }.count
    listsAgree = Set(table.occupied) == Set(statuses.keys)
  }
}

/// Reads replacement choices from the selected wall switch on every attempt.
@MainActor
public final class InstantSwitchManager {
  public static let shared = InstantSwitchManager()
  private static var active = Set<String>()
  private let pause: @MainActor (Int) async throws -> Void

  public convenience init() {
    self.init(pause: { ms in try await Task.sleep(for: .milliseconds(ms)) })
  }
  @available(*, deprecated, message: "Use init(). Replacement no longer uses local history.")
  public convenience init(defaults: UserDefaults) { self.init() }
  init(pause: @escaping @MainActor (Int) async throws -> Void) {
    self.pause = pause
  }

  func exclusive<T>(_ scope: String, _ body: @MainActor () async throws -> T) async throws -> T {
    guard Self.active.insert(scope).inserted else { throw PairingFailure.busy }
    defer { Self.active.remove(scope) }
    return try await body()
  }

  private func identifier(_ remote: Data) throws -> Data {
    guard let id = MasterPairing.identifier(remote), remote.contains(where: { $0 != 0 }),
          remote.contains(where: { $0 != 255 }) else { throw PairingFailure.invalidRemote }
    return id
  }

  func replacementChoices(on target: any PairingTarget, serviceData: Data) async throws -> [ReplacementChoice] {
    let scope = target.historyScope
    return try await exclusive(scope) {
      let incoming = try identifier(Data(serviceData.prefix(6)))
      let table = try PeerTable(await target.readTable())
      guard table.occupied.count == 2, !table.occupied.contains(incoming) else { return [] }
      let statuses = await target.replacementStatuses()
      if statuses[incoming] == .verified { return [] }
      guard statuses[incoming] == nil else { throw PairingFailure.inconsistentRemotes }
      return try table.occupied.enumerated().map { index, peer in
        let selection = try RemovalSelection(mapping: peer, table: table, statusIDs: Set(statuses.keys))
        return ReplacementChoice(slot: index + 1, savedIDSuffix: String(decoding: peer.suffix(8), as: UTF8.self),
                                 status: statuses[selection.pairingID] ?? .unknown, scope: scope,
                                 table: table.raw, incoming: incoming, selection: selection)
      }
    }
  }

  func pair(on target: any PairingTarget, endScan: @escaping @MainActor @Sendable () -> Void = {},
            serviceData: Data, replacing choice: ReplacementChoice? = nil,
            beforeWrite: @escaping RemoteCheck = {}) async throws -> PairingReceipt {
    let scope = target.historyScope
    return try await exclusive(scope) {
      let remote = Data(serviceData.prefix(6))
      let incoming = try identifier(remote)
      @MainActor @Sendable func snapshot() async throws -> PeerTable {
        guard target.historyScope == scope else { throw PairingFailure.identityMismatch }
        return try PeerTable(await target.readTable())
      }
      let initial = try await snapshot()
      if let choice {
        guard choice.scope == scope else { throw PairingFailure.identityMismatch }
        guard choice.incoming == incoming else { throw PairingFailure.invalidRemote }
        guard choice.table == initial.raw else { throw PairingFailure.staleTable }
      }
      if let index = initial.slots.firstIndex(of: incoming) {
        return PairingReceipt(
          slot: index + 1, wasAlreadyPaired: true, removedSlot: nil,
          previousEntryChangedByDevice: false, event: nil)
      }

      var ready = initial
      var removed: Int?
      if initial.occupied.count == 2 {
        let statuses = await target.replacementStatuses()
        if statuses[incoming] == .verified, choice == nil {
          for (index, peer) in initial.occupied.enumerated() {
            let match = try RemovalSelection(mapping: peer, table: initial, statusIDs: Set(statuses.keys))
            if match.pairingID == incoming {
              return PairingReceipt(slot: index + 1, wasAlreadyPaired: true, removedSlot: nil,
                                    previousEntryChangedByDevice: false, event: nil)
            }
          }
        }
        guard let choice else { throw PairingFailure.replacementRequired }
        let selection = choice.selection
        guard selection.statusIDs == Set(statuses.keys), !selection.statusIDs.contains(incoming),
              statuses[selection.pairingID] == choice.status
        else { throw PairingFailure.staleTable }
        let index = choice.slot - 1
        guard initial.slots.indices.contains(index), let peer = initial.slots[index]
        else { throw PairingFailure.staleTable }
        guard try await snapshot() == initial else { throw PairingFailure.staleTable }
        try Task.checkCancellation()
        try await target.remove(selection, from: initial.raw) {
          try await beforeWrite()
          let fresh = await target.replacementStatuses()
          guard Set(fresh.keys) == selection.statusIDs, fresh[selection.pairingID] == choice.status,
                try await snapshot() == initial
          else { throw PairingFailure.staleTable }
          try Task.checkCancellation()
        }
        let keep = Set(initial.occupied).subtracting([peer])
        // Firmware may compact the table. Check membership, not position.
        var vacancy: PeerTable?
        for delay in [0, 250, 750, 1500, 2500, 5000, 5000, 5000, 5000, 5000] {
          try await pause(delay)
          let observed = try await snapshot()
          let live = Set(await target.replacementStatuses().keys)
          #if DEBUG
          print("[IDeviceKit] Removal readback · slot \(index + 1), \(observed.occupied.count) mappings, \(live.count) peers, selected present \(live.contains(selection.pairingID)), survivor present \(live.contains(selection.survivorID))")
          #endif
          guard live.isSubset(of: selection.statusIDs),
                observed == initial || Set(observed.occupied) == keep
          else { throw PairingFailure.staleTable }
          if Set(observed.occupied) == keep, live == [selection.survivorID] {
            vacancy = observed
            break
          }
        }
        guard let vacancy else { throw PairingFailure.removalUnconfirmed }
        ready = vacancy
        removed = index + 1
      }

      guard try await snapshot() == ready else { throw PairingFailure.staleTable }
      try Task.checkCancellation()
      var event: PairingEvent?
      var failure: Error?
      do {
        event = try await target.associate(remote, with: ready.raw) {
          // Keep scanning through a possible removal, then release the phone's
          // scan immediately after the last freshness check, as RelayScope did.
          try await beforeWrite()
          endScan()
        }
      } catch PairingFailure.reverifying {
        throw removed == nil ? PairingFailure.reverifying : PairingFailure.replacementIncomplete
      } catch PairingFailure.signalMissing {
        throw removed == nil ? PairingFailure.signalMissing : PairingFailure.replacementIncomplete
      } catch PairingFailure.invalidRemote {
        throw removed == nil ? PairingFailure.invalidRemote : PairingFailure.replacementIncomplete
      } catch { failure = error }
      // A lost acknowledgement or a different event address cannot justify
      // resending a mutation. Confirm the requested ID through a separate read.
      var latest: PeerTable?
      for delay in [0, 300, 900, 1800, 3000] {
        try await pause(delay)
        let observed = try await snapshot()
        #if DEBUG
        print("[IDeviceKit] Readback \(observed.occupied.count)/2 occupied, changed \(observed != ready), selected \(observed.occupied.contains(incoming))")
        #endif
        var confirmed = incoming
        // The second peer's status ID can differ from its stored ID. Correlate
        // the selected radio's success with one addition in both HomeKit views.
        if !observed.occupied.contains(incoming), event?.result == .success,
           event?.matchesRadio == true, ready.occupied.count == 1,
           let incumbent = ready.occupied.first, observed.occupied.count == 2,
           observed.occupied.contains(incumbent),
           let added = observed.occupied.first(where: { $0 != incumbent }) {
          let verified = await target.verifiedPeers()
          if verified.count == 2, verified.contains(incumbent) {
            guard try await snapshot() == observed else { throw PairingFailure.staleTable }
            confirmed = added
          }
        }
        if let index = observed.slots.firstIndex(of: confirmed) {
          let survivors = Set(observed.occupied)
          let changed = !Set(ready.occupied).isSubset(of: survivors)
          return PairingReceipt(
            slot: index + 1, wasAlreadyPaired: false, removedSlot: removed,
            previousEntryChangedByDevice: changed, event: event)
        }
        latest = observed
      }
      if removed != nil { throw PairingFailure.replacementIncomplete }
      if let latest, latest != ready { throw PairingFailure.staleTable }
      if let failure { throw failure }
      if let event, event.result.code != 0 {
        throw PairingFailure.deviceStatus(.result, event.result.code)
      }
      throw PairingFailure.noConfirmation
    }
  }
}
