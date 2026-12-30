import Foundation
import Testing

@testable import IDeviceKit

private func portable(_ i: UInt8) -> Data { Data([2, 1, 2, 3, 4, i]) }
private func address(_ i: UInt8) -> Data { MasterPairing.identifier(portable(i))! }
private func tableBytes(_ rows: [UInt8?]) -> Data {
  var d = Data([0x92])
  for r in rows {
    if let r {
      d += Data([0x82, 1, 0xc4, 17]) + address(r) + Data([2, 10])
    } else {
      d += Data([0x82, 1, 0xc4, 0, 2, 0])
    }
  }
  return d
}
@Test func reverificationRequiresMatchingUnreachableSavedPeer() {
  let baseline = tableBytes([7, nil])
  let header = Data([0x91, 0x84, 1, 1, 2, 0xc2, 9, 0xc4, 17])
  let row = header + address(7) + Data([10, 0xa8]) + Data("IDEV0020".utf8)
  func hint(_ metadata: Data, state: Int = 6, table: Data = baseline) -> Bool {
    SecondaryStatus.reverifyingUnreachablePeer(state: state, metadata: metadata, table: table)
  }
  #expect(hint(row))
  #expect(!hint(row, state: 3))
  #expect(!hint(row, table: tableBytes([5, nil])))
  #expect(!hint(row, table: tableBytes([nil, nil])))
  #expect(!hint(row, table: tableBytes([7, 8])))
  #expect(!hint(row + Data([0])))
  for n in 0..<row.count { #expect(!hint(Data(row.prefix(n)))) }
  var verified = row
  verified[3] = 6
  #expect(!hint(verified))
  #expect((try? SecondaryStatus.ids(verified, withStatus: 6)) == Set([address(7)]))
  var repeated = row
  repeated[4] = 1
  #expect(!hint(repeated))
}

@Test func readOnlySlotReportSeparatesMissingAndUnreachablePeers() throws {
  let full = try PeerTable(tableBytes([1, 2]))
  let healthy = RemoteSlotReport(table: full, statuses: [address(2): .unreachable, address(1): .verified])
  #expect(healthy.listsAgree && healthy.verifiedCount == 1)
  #expect(healthy.rows.map(\.status) == [.verified, .unreachable])
  let mismatch = RemoteSlotReport(table: full, statuses: [address(1): .verified, address(9): .unreachable])
  #expect(!mismatch.listsAgree && mismatch.liveCount == 2)
  #expect(mismatch.rows[1].savedIDSuffix == "03:04:02" && mismatch.rows[1].status == .unknown)
  let open = RemoteSlotReport(table: try PeerTable(tableBytes([nil, 2])), statuses: [address(2): .verified])
  #expect(open.listsAgree && open.rows[0].savedIDSuffix == nil && open.rows[1].id == 2)
}

@Test func verifiedStatusRequiresCompleteDistinctPeers() throws {
  func row(_ n: UInt8) -> Data { Data([0x82, 1, 6, 9, 0xc4, 17]) + address(n) }
  let rows = Data([0x92]) + row(7) + row(8)
  #expect(try SecondaryStatus.ids(rows, withStatus: 6) == Set([address(7), address(8)]))
  #expect(throws: PairingFailure.invalidResponse) {
    try SecondaryStatus.ids(Data([0x92]) + row(7) + row(7), withStatus: 6)
  }
  var malformed = rows
  malformed[7] = 0
  #expect(throws: PairingFailure.invalidResponse) {
    try SecondaryStatus.ids(malformed, withStatus: 6)
  }
}

@MainActor final class SimulatedWall: PairingTarget {
  var historyScope = UUID().uuidString
  var rows: [UInt8?] = [nil, nil]
  var removed = [UInt8]()
  var additions = [UInt8]()
  var stalled = false, reject = false, compact = false, failPair = false
  var race = false, firmwareRefresh = false, lostReply = false
  var reads = 0
  var eventFailure = false
  var savedAs: UInt8?
  var radio: Data?
  var verified = Set<Data>()
  func verifiedPeers() async -> Set<Data> { verified }
  var statuses = [Data: ReplacementChoice.Status]()
  var removalIDs = [Data]()
  func replacementStatuses() async -> [Data: ReplacementChoice.Status] {
    if !statuses.isEmpty { return statuses }
    return Dictionary(uniqueKeysWithValues: rows.compactMap { $0 }.map { (address($0), .verified) })
  }
  var reenter: (@MainActor () async -> Void)?
  func readTable() async throws -> Data {
    reads += 1
    if race && reads == 2 { rows.swapAt(0, 1) }
    return tableBytes(rows)
  }
  func remove(_ selection: RemovalSelection, from table: Data, beforeWrite: @escaping RemoteCheck) async throws {
    try await beforeWrite()
    #expect(table == tableBytes(rows))
    if reject { throw PairingFailure.rejected(0x8002) }
    guard let i = rows.firstIndex(where: { $0.map(address) == selection.mapping }), let n = rows[i] else {
      throw PairingFailure.invalidTable
    }
    removed.append(n)
    removalIDs.append(selection.pairingID)
    if !stalled {
      rows[i] = nil
      statuses.removeValue(forKey: selection.pairingID)
    }
    if compact && rows[0] == nil { rows.swapAt(0, 1) }
  }
  func associate(_ remote: Data, with table: Data, beforeWrite: @escaping RemoteCheck) async throws -> PairingEvent? {
    try await beforeWrite()
    #expect(tableBytes(rows) == table)
    if let reenter { await reenter() }
    guard let i = rows.firstIndex(of: nil), let n = remote.last else {
      throw PairingFailure.invalidTable
    }
    additions.append(n)
    if failPair { throw PairingFailure.rejected(0x8015) }
    if eventFailure {
      return PairingEvent(
        Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 25, 9, 5, 194, 6, 196, 6, 8, 7, 6, 5, 4, 3, 205, 128, 17]),
        remote: remote)
    }
    rows[firmwareRefresh ? 0 : i] = savedAs ?? n
    if lostReply { throw PairingFailure.invalidResponse }
    return PairingEvent(
      Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 23, 9, 5, 194, 6, 196, 6, 8, 7, 6, 5, 4, 3, 0]),
      remote: remote, radio: radio)
  }
}
@MainActor private func manager() -> InstantSwitchManager {
  .init(pause: { _ in })
}

@MainActor private func choice(_ wall: SimulatedWall, incoming: UInt8, slot: Int) async throws -> ReplacementChoice {
  let options = try await manager().replacementChoices(on: wall, serviceData: portable(incoming))
  return try #require(options.first { $0.slot == slot })
}

@MainActor @Test func secondSlotWithDifferentDiscoveryAndSavedIDs() async throws {
  let wall = SimulatedWall()
  wall.rows = [7, nil]
  wall.savedAs = 9
  wall.radio = Data([8, 7, 6, 5, 4, 3])
  // Only the original peer's ID overlaps the two HomeKit characteristics.
  wall.verified = [address(7), address(8)]
  let m = manager()
  let result = try await m.pair(on: wall, serviceData: portable(2))
  #expect(result.slot == 2 && result.event?.matchesRadio == true)
  #expect(result.event?.matchesAdvertisement == false && !result.previousEntryChangedByDevice)
  #expect(wall.removed.isEmpty && wall.additions == [2])
  wall.savedAs = nil
  let selected = try await choice(wall, incoming: 5, slot: 2)
  _ = try await m.pair(on: wall, serviceData: portable(5), replacing: selected)
  #expect(wall.removed == [9] && wall.rows == [7,5])
}

@MainActor @Test func countChangeAloneCannotConfirmAnUnrelatedRemote() async throws {
  for matchRadio in [true, false] {
    let wall = SimulatedWall()
    wall.rows = [7, nil]
    wall.savedAs = 9
    if matchRadio { wall.radio = Data([8, 7, 6, 5, 4, 3]) }
    else { wall.verified = [address(7), address(9)] }
    await #expect(throws: PairingFailure.staleTable) {
      try await manager().pair(on: wall, serviceData: portable(2))
    }
    #expect(wall.removed.isEmpty && wall.additions == [2])
  }
}

@MainActor @Test func radioSuccessRequiresTheOriginalVerifiedRemote() async throws {
  let wall = SimulatedWall()
  wall.rows = [7, nil]
  wall.savedAs = 9
  wall.radio = Data([8, 7, 6, 5, 4, 3])
  wall.verified = [address(5), address(8)]
  await #expect(throws: PairingFailure.staleTable) {
    try await manager().pair(on: wall, serviceData: portable(2))
  }
  #expect(wall.additions == [2] && wall.removed.isEmpty)
}

@MainActor @Test func automaticPlacementAndExplicitReplacement() async throws {
  let wall = SimulatedWall()
  let m = manager()
  let a = try await m.pair(on: wall, serviceData: portable(1))
  let b = try await m.pair(on: wall, serviceData: portable(2))
  #expect(a.slot == 1 && b.slot == 2 && wall.removed.isEmpty)
  #expect(a.event?.matchesAdvertisement == false && a.event?.result == .success)
  let duplicate = try await m.pair(on: wall, serviceData: portable(1))
  #expect(duplicate.wasAlreadyPaired && wall.additions == [1, 2])
  let first = try await choice(wall, incoming: 3, slot: 1)
  let c = try await manager().pair(on: wall, serviceData: portable(3), replacing: first)
  #expect(c.removedSlot == 1 && c.slot == 1 && wall.rows == [3, 2])
  let second = try await choice(wall, incoming: 4, slot: 2)
  let d = try await manager().pair(on: wall, serviceData: portable(4), replacing: second)
  #expect(d.removedSlot == 2 && d.slot == 2 && wall.rows == [3, 4])
  #expect(wall.removed == [1, 2])
}

@MainActor @Test func freeFirstAndUntimedIncumbent() async throws {
  let wall = SimulatedWall()
  wall.rows = [nil, 7]
  let result = try await manager().pair(on: wall, serviceData: portable(2))
  #expect(result.slot == 1 && wall.removed.isEmpty)
  wall.rows.swapAt(0, 1)
  let selected = try await choice(wall, incoming: 3, slot: 2)
  let next = try await manager().pair(on: wall, serviceData: portable(3), replacing: selected)
  #expect(next.removedSlot == 2 && wall.rows == [7, 3] && wall.removed == [2])
}

@MainActor @Test func replacementNeedsConfirmationEvenWithLocalPairings() async throws {
  let a = SimulatedWall()
  _ = try await manager().pair(on: a, serviceData: portable(1))
  _ = try await manager().pair(on: a, serviceData: portable(2))
  await #expect(throws: PairingFailure.replacementRequired) {
    try await manager().pair(on: a, serviceData: portable(3))
  }
  #expect(a.removed.isEmpty && a.additions == [1, 2])
}

@MainActor @Test func fullSwitchFromAnotherControllerOffersEitherSlot() async throws {
  for slot in 1...2 {
    let wall = SimulatedWall()
    wall.rows = [1, 2]
    wall.statuses = [address(1): .verified, address(9): .unreachable]
    let options = try await manager().replacementChoices(on: wall, serviceData: portable(3))
    #expect(options.map(\.slot) == [1, 2])
    #expect(options.map(\.savedIDSuffix) == ["03:04:01", "03:04:02"])
    #expect(options.map(\.pairingIDSuffix) == ["03:04:01", "03:04:09"])
    #expect(options.map(\.status) == [.verified, .unreachable])
    #expect(wall.removed.isEmpty && wall.additions.isEmpty)
    let receipt = try await manager().pair(on: wall, serviceData: portable(3), replacing: options[slot - 1])
    #expect(receipt.removedSlot == slot && wall.removed == [UInt8(slot)])
    #expect(wall.removalIDs == [address(slot == 1 ? 1 : 9)])
    #expect(wall.rows == (slot == 1 ? [3, 2] : [1, 3]))
  }
}

@MainActor @Test func uncorrelatedStatusRowsCannotAuthorizeRemoval() async throws {
  let wall = SimulatedWall()
  wall.rows = [1, 2]
  for ids: [UInt8] in [[7, 8], [1]] {
    wall.statuses = Dictionary(uniqueKeysWithValues: ids.map { (address($0), .unreachable) })
    await #expect(throws: PairingFailure.inconsistentRemotes) {
      try await manager().replacementChoices(on: wall, serviceData: portable(3))
    }
  }
  #expect(wall.removed.isEmpty && wall.additions.isEmpty)
}

@MainActor @Test func replacementRechecksIdentityAndReachabilityBeforeSending() async throws {
  for changedID in [true, false] {
    let wall = SimulatedWall()
    wall.rows = [1, 2]
    wall.statuses = [address(1): .verified, address(9): .unreachable]
    let reviewed = try await choice(wall, incoming: 3, slot: 2)
    await #expect(throws: PairingFailure.staleTable) {
      try await manager().pair(on: wall, serviceData: portable(3), replacing: reviewed) {
        wall.statuses = [address(1): .verified, address(changedID ? 2 : 9): .verified]
      }
    }
    #expect(wall.removed.isEmpty && wall.additions.isEmpty)
  }
}

@MainActor @Test func verifiedStatusIDPreventsDuplicatePairing() async throws {
  let wall = SimulatedWall()
  wall.rows = [1, 2]
  wall.statuses = [address(1): .verified, address(9): .verified]
  let options = try await manager().replacementChoices(on: wall, serviceData: portable(9))
  #expect(options.isEmpty)
  let receipt = try await manager().pair(on: wall, serviceData: portable(9))
  #expect(receipt.wasAlreadyPaired && receipt.slot == 2)
  #expect(wall.removed.isEmpty && wall.additions.isEmpty)
}

@MainActor @Test func associationWaitsForBothViewsToReportTheSurvivor() async throws {
  let wall = SimulatedWall()
  wall.rows = [1, 2]
  wall.statuses = [address(1): .verified, address(9): .unreachable]
  wall.stalled = true
  let reviewed = try await choice(wall, incoming: 3, slot: 2)
  let controller = InstantSwitchManager { delay in
    if wall.removed.isEmpty || !wall.additions.isEmpty { return }
    if delay == 250 { wall.rows[1] = nil }
    if delay == 750 { wall.statuses.removeValue(forKey: address(9)) }
  }
  wall.reenter = { #expect(wall.statuses.count == 1) }
  let receipt = try await controller.pair(on: wall, serviceData: portable(3), replacing: reviewed)
  #expect(receipt.removedSlot == 2 && wall.removalIDs == [address(9)] && wall.additions == [3])
}

@MainActor @Test func freeSlotAndDuplicateSkipReplacement() async throws {
  let wall = SimulatedWall()
  wall.rows = [1, nil]
  #expect(try await manager().replacementChoices(on: wall, serviceData: portable(3)).isEmpty)
  wall.rows = [1, 2]
  #expect(try await manager().replacementChoices(on: wall, serviceData: portable(2)).isEmpty)
  #expect(try await manager().pair(on: wall, serviceData: portable(2)).wasAlreadyPaired)
  #expect(wall.removed.isEmpty && wall.additions.isEmpty)
}

@MainActor @Test func choiceIsBoundToSwitchRemoteAndReviewedTable() async throws {
  let a = SimulatedWall(), b = SimulatedWall()
  a.rows = [1, 2]
  b.rows = a.rows
  let selected = try await choice(a, incoming: 3, slot: 1)
  await #expect(throws: PairingFailure.identityMismatch) {
    try await manager().pair(on: b, serviceData: portable(3), replacing: selected)
  }
  await #expect(throws: PairingFailure.invalidRemote) {
    try await manager().pair(on: a, serviceData: portable(4), replacing: selected)
  }
  a.rows = [2, 1]
  await #expect(throws: PairingFailure.staleTable) {
    try await manager().pair(on: a, serviceData: portable(3), replacing: selected)
  }
  a.rows = [1, 2]
  await #expect(throws: PairingFailure.staleTable) {
    try await manager().pair(on: a, serviceData: portable(3), replacing: selected) { a.rows = [1, 4] }
  }
  #expect(a.removed.isEmpty && a.additions.isEmpty && b.removed.isEmpty && b.additions.isEmpty)
}

@MainActor @Test func compactedSurvivorAndFailedReplacement() async throws {
  let wall = SimulatedWall()
  for n: UInt8 in [1, 2] { _ = try await manager().pair(on: wall, serviceData: portable(n)) }
  wall.compact = true
  let first = try await choice(wall, incoming: 3, slot: 1)
  let result = try await manager().pair(on: wall, serviceData: portable(3), replacing: first)
  #expect(wall.rows == [2, 3] && result.slot == 2 && result.removedSlot == 1)
  wall.failPair = true
  let next = try await choice(wall, incoming: 4, slot: 1)
  await #expect(throws: PairingFailure.replacementIncomplete) {
    try await manager().pair(on: wall, serviceData: portable(4), replacing: next)
  }
  #expect(wall.rows == [3, nil] && wall.removed == [1, 2])
  wall.failPair = false
  _ = try await manager().pair(on: wall, serviceData: portable(4))
  #expect(wall.removed == [1, 2] && wall.rows == [3, 4])
}

@MainActor @Test func staleOrRejectedRemovalStops() async throws {
  let wall = SimulatedWall()
  for n: UInt8 in [1, 2] { _ = try await manager().pair(on: wall, serviceData: portable(n)) }
  let initial = try await choice(wall, incoming: 3, slot: 1)
  wall.reads = 0
  wall.race = true
  await #expect(throws: PairingFailure.staleTable) {
    try await manager().pair(on: wall, serviceData: portable(3), replacing: initial)
  }
  #expect(wall.removed.isEmpty)
  wall.reject = true
  let current = try await choice(wall, incoming: 3, slot: 2)
  await #expect(throws: PairingFailure.rejected(0x8002)) {
    try await manager().pair(on: wall, serviceData: portable(3), replacing: current)
  }
  wall.reject = false
  wall.stalled = true
  await #expect(throws: PairingFailure.removalUnconfirmed) {
    try await manager().pair(on: wall, serviceData: portable(3), replacing: current)
  }
  #expect(wall.additions == [1, 2])
}

@MainActor @Test func firmwareRefreshAndLostReply() async throws {
  let wall = SimulatedWall()
  wall.rows = [1, nil]
  wall.firmwareRefresh = true
  wall.lostReply = true
  let result = try await manager().pair(on: wall, serviceData: portable(2))
  #expect(result.previousEntryChangedByDevice && result.slot == 1 && wall.removed.isEmpty)
  #expect(wall.additions == [2])
}

@MainActor @Test func guardReentrancy() async throws {
  let wall = SimulatedWall()
  wall.reenter = { [weak wall] in
    guard let wall else { return }
    await #expect(throws: PairingFailure.busy) {
      try await manager().pair(on: wall, serviceData: portable(7))
    }
  }
  _ = try await manager().pair(on: wall, serviceData: portable(3))
  #expect(wall.additions == [3])
}
@Test func removalWireFormat() throws {
  let table = try PeerTable(tableBytes([1, 2]))
  let selection = try RemovalSelection(mapping: address(2), table: table, statusIDs: [address(1), address(9)])
  let frame = try RemoveRemote.frame(selection, sequence: 4, table: table)
  #expect(
    frame == Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 33, 12, 4, 194, 21, 196, 17])
      + Data("02:01:02:03:04:09".utf8))
  let reply = Data([206, 71, 73, 80, 49, 206, 0, 0, 0, 19, 13, 4, 194, 206, 0, 0, 0, 0, 22])
  try RemoveRemote.check(reply, sequence: 4)
  #expect(throws: PairingFailure.invalidResponse) { try RemoveRemote.check(reply, sequence: 5) }
  var denied = reply
  denied[16] = 128
  denied[17] = 2
  #expect(throws: PairingFailure.rejected(0x8002)) { try RemoveRemote.check(denied, sequence: 4) }
  #expect(throws: PairingFailure.invalidTable) { try PeerTable(tableBytes([1, 1])) }
  #expect(throws: PairingFailure.inconsistentRemotes) {
    try RemovalSelection(mapping: address(3), table: table, statusIDs: [address(1), address(2)])
  }
}

@MainActor @Test func pairingErrorIsAdvisoryUntilReadback() async throws {
  let wall = SimulatedWall()
  wall.eventFailure = true
  wall.rows = [nil, 2]
  await #expect(throws: PairingFailure.deviceStatus(.result, 0x8011)) {
    try await manager().pair(on: wall, serviceData: portable(1))
  }
  #expect(wall.rows == [nil, 2] && wall.removed.isEmpty)
  #expect(wall.additions == [1] && wall.reads == 7)
}

@MainActor @Test func freeSecondSlotDoesNotRequireRemovalOrRetry() async throws {
  let wall = SimulatedWall()
  wall.rows = [7, nil]
  wall.eventFailure = true
  var events = [String]()
  await #expect(throws: PairingFailure.deviceStatus(.result, 0x8011)) {
    try await manager().pair(on: wall, endScan: { events.append("stop") },
                             serviceData: portable(2), beforeWrite: { events.append("fresh") })
  }
  #expect(events == ["fresh", "stop"])
  #expect(wall.rows == [7, nil] && wall.removed.isEmpty && wall.additions == [2])
  #expect(PairingFailure.deviceStatus(.result, 0x8011).localizedDescription.contains("unchanged"))
  #expect(!PairingFailure.deviceStatus(.request, 0x8011).localizedDescription.contains("unchanged"))
  wall.eventFailure = false
  let result = try await manager().pair(on: wall, serviceData: portable(2))
  #expect(result.slot == 2 && !result.previousEntryChangedByDevice)
  #expect(wall.rows == [7, 2] && wall.removed.isEmpty)
}

@Test func rescanOnlyForAssociationFailures() {
  for source: PairingFailure.Operation in [.request, .result] {
    let failure = PairingFailure.deviceStatus(source, 0x8011)
    #expect(failure.suggestsRescan)
    #expect(failure.localizedDescription.contains(source.rawValue))
    #expect(failure.localizedDescription.contains("0x8011"))
    #expect(!PairingFailure.deviceStatus(source, 0x8013).suggestsRescan)
  }
  for source: PairingFailure.Operation in [.verification, .removal, .registration, .discovery, .identification] {
    #expect(!PairingFailure.deviceStatus(source, 0x8011).suggestsRescan)
  }
  #expect(!PairingFailure.replacementIncomplete.suggestsRescan)
  #expect(PairingFailure.translate(VerifyError.denied(0x8011)) as? PairingFailure == .deviceStatus(.verification, 0x8011))
}

@MainActor @Test func expiredScanStopsBeforeAnyWrite() async throws {
  let wall = SimulatedWall()
  let m = manager()
  await #expect(throws: PairingFailure.invalidRemote) {
    try await m.pair(on: wall, serviceData: portable(1)) { throw PairingFailure.invalidRemote }
  }
  #expect(wall.additions.isEmpty)
  for n: UInt8 in [1, 2] { _ = try await m.pair(on: wall, serviceData: portable(n)) }
  let selected = try await choice(wall, incoming: 3, slot: 2)
  await #expect(throws: PairingFailure.invalidRemote) {
    try await m.pair(on: wall, serviceData: portable(3), replacing: selected) { throw PairingFailure.invalidRemote }
  }
  #expect(wall.removed.isEmpty && wall.additions == [1, 2])
}
