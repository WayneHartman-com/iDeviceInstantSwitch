#if os(iOS) || targetEnvironment(macCatalyst)
  import Foundation
  @preconcurrency import HomeKit
  import CoreBluetooth

  /// A primary selected by the host from its authorized HomeKit inventory.
  /// Local Wi-Fi must reach this device on TCP 50008.
  @MainActor
  public final class HomeKitPrimary: PairingTarget {
    private let accessory: HMAccessory
    private var address: String?
    private let table: HMCharacteristic
    private let services: HMCharacteristic
    private let pairingState: HMCharacteristic?
    private let secondaryStatus: HMCharacteristic?
    private let request: HMCharacteristic
    private let response: HMCharacteristic
    let historyScope: String

    public nonisolated static let supportedModel = "IDEV0008"
    public nonisolated static let supportedFirmware = "1.9.11"

    nonisolated static func supports(model: String?, manufacturer: String?, firmware: String?) -> Bool {
      model == supportedModel && manufacturer == "iDevices LLC" && firmware == supportedFirmware
    }

    /// Identifies hardware with the model and firmware tested during development.
    /// Discovery is separate from service validation and reachability.
    public static func supports(_ accessory: HMAccessory) -> Bool {
      supports(model: accessory.model, manufacturer: accessory.manufacturer, firmware: accessory.firmwareVersion)
    }

    /// Bind one authorized Apple Home accessory to its vendor characteristics.
    /// - Parameters:
    ///   - accessory: The wired switch selected from this HomeKit session.
    ///   - address: Optional private IPv4 override. Omit for Bonjour discovery.
    /// - Throws: Invalid addresses and unsupported hardware are rejected before any I/O.
    public init(accessory: HMAccessory, address: String? = nil) throws {
      guard Self.supports(accessory) else { throw PairingFailure.unsupportedPrimary }
      if let address, GoIPWiFi.localIP(address) == nil { throw PairingFailure.addressUnavailable }
      let control = "-2C68-4C9A-9BA5-BACB2B243D0D"
      let peer = "-AA3A-4CD9-BC24-7422E5153D23"
      func field(_ service: String, _ type: String) throws -> HMCharacteristic {
        let found = accessory.services.filter { $0.serviceType == service }.flatMap(
          \.characteristics
        )
        .filter { $0.characteristicType == type }
        guard found.count == 1, let first = found.first else {
          throw PairingFailure.unsupportedPrimary
        }
        return first
      }
      table = try field("087CE301" + peer, "087CE304" + peer)
      pairingState = try? field("087CE301" + peer, "087CE302" + peer)
      secondaryStatus = try? field("087CE301" + peer, "087CE303" + peer)
      services = try field("087CE301" + peer, "087CE305" + peer)
      request = try field("CC3CE401" + control, "CC3CE402" + control)
      response = try field("CC3CE401" + control, "CC3CE403" + control)
      self.accessory = accessory
      self.address = address
      historyScope = accessory.uniqueIdentifier.uuidString
    }

    private func read(_ c: HMCharacteristic) async throws -> Data {
      guard accessory.isReachable else { throw PairingFailure.unreachable }
      try await c.readValue()
      guard let data = c.value as? Data else { throw PairingFailure.invalidResponse }
      return data
    }

    func readTable() async throws -> Data {
      guard try await read(services) == Data([0x91, 10]) else {
        throw PairingFailure.unsupportedPrimary
      }
      return try await read(table)
    }

    /// Read both lists through HomeKit. Never opens a pairing session.
    public func remoteSlotReport() async throws -> RemoteSlotReport {
      let saved = try PeerTable(await readTable())
      let statuses = try await readStatuses()
      guard try await readTable() == saved.raw else { throw PairingFailure.staleTable }
      return RemoteSlotReport(table: saved, statuses: statuses)
    }

    func replacementStatuses() async -> [Data: ReplacementChoice.Status] {
      (try? await readStatuses()) ?? [:]
    }

    private func readStatuses() async throws -> [Data: ReplacementChoice.Status] {
      guard let secondaryStatus else { throw PairingFailure.unsupportedPrimary }
      let records = try SecondaryStatus.statuses(await read(secondaryStatus))
      // Skip unused and deleting rows. Never authorize another removal
      // based on one of those transitional IDs.
      guard !records.values.contains(0), !records.values.contains(9) else { throw PairingFailure.busy }
      return records.mapValues { code in
        switch code {
        case 1: .unreachable
        case 6: .verified
        default: .unknown
        }
      }
    }

    func verifiedPeers() async -> Set<Data> {
      guard let pairingState, let secondaryStatus, accessory.isReachable else { return [] }
      do {
        try await pairingState.readValue()
        guard (pairingState.value as? NSNumber)?.intValue == 3 else { return [] }
        return try SecondaryStatus.ids(await read(secondaryStatus), withStatus: 6)
      } catch { return [] }
    }

    /// A free slot and an unreachable saved remote can coexist.
    /// Missing or unexpected status data does not prevent normal pairing.
    public func isReverifyingUnavailableRemote() async -> Bool {
      guard let pairingState, let secondaryStatus, accessory.isReachable else { return false }
      do {
        try await pairingState.readValue()
        guard let state = pairingState.value as? NSNumber, state.intValue == 6 else { return false }
        let status = try await read(secondaryStatus)
        let peers = try await read(table)
        return SecondaryStatus.reverifyingUnreachablePeer(state: state.intValue, metadata: status, table: peers)
      } catch { return false }
    }

    /// Restart only on explicit user confirmation. No registration, removal or retry.
    /// Require the original saved peer and a return to verified master state.
    public func restartForReverification() async throws {
      do {
        try await InstantSwitchManager.shared.exclusive(historyScope) {
          let baseline = try await readTable()
          let original = try PeerTable(baseline)
          guard original.occupied.count == 1, await isReverifyingUnavailableRemote()
          else { throw PairingFailure.staleTable }
          let bridge = try await authenticatedInfo()
          _ = try await execute(.restart, table: baseline, bridge: bridge) { [self] in
            guard await isReverifyingUnavailableRemote(), try await readTable() == baseline
            else { throw PairingFailure.staleTable }
          }
          for _ in 0..<20 {
            try await Task.sleep(for: .seconds(3))
            guard await verifiedPeers() == Set(original.occupied) else { continue }
            guard try await readTable() == baseline else { throw PairingFailure.staleTable }
            return
          }
          throw PairingFailure.restartUnconfirmed
        }
      } catch { throw PairingFailure.translate(error) }
    }

    private func exchange(_ packet: Data, sequence: UInt64, operation: PairingFailure.Operation) async throws -> Data {
      try Task.checkCancellation()
      try await request.writeValue(packet)
      let reply = try await read(response)
      guard let h = GoIPHeader(reply), !h.multipart, h.sequence == sequence else {
        throw PairingFailure.invalidResponse
      }
      guard h.code == 0 else { throw PairingFailure.deviceStatus(operation, h.code) }
      return reply
    }

    private func authenticatedInfo() async throws -> OwnerBridge {
      guard try await read(response).isEmpty else { throw PairingFailure.busy }
      let a = try await exchange(OwnerBridge.getID, sequence: 1, operation: .identification)
      let b = try await exchange(OwnerBridge.getPublicInfo, sequence: 2, operation: .identification)
      let bridge = try OwnerBridge(a: a, b: b)
      if address == nil {
        address = try await BonjourLookup().resolve(id: bridge.id)
      }
      guard let address else { throw PairingFailure.addressUnavailable }
      let result = await GoIPWiFi.check(address: address)
      switch result {
      case .timedOut: throw PairingFailure.timedOut
      case .unavailable: throw PairingFailure.unreachable
      case .rejected(let code): throw PairingFailure.deviceStatus(.discovery, UInt64(code))
      default: break
      }
      guard bridge.matches(result) else {
        throw PairingFailure.identityMismatch
      }
      return bridge
    }

    var registered: Bool { UserDefaults.standard.bool(forKey: registrationKey) }
    private var registrationKey: String { "IDeviceKit.registered." + historyScope }

    func prepare(register: Bool) async throws {
      let baseline = try await readTable()
      _ = try PeerTable(baseline)
      let bridge = try await authenticatedInfo()
      let local = try ControllerIdentity.keychain(createIfMissing: register).identity
      try local.selfCheck()
      if register {
        let key = registrationKey
        guard !UserDefaults.standard.bool(forKey: key) else {
          throw PairingFailure.registrationAlreadyAttempted
        }
        let data = try await exchange(bridge.registration(local), sequence: 3, operation: .registration)
        guard let h = GoIPHeader(data), h.type == 13, h.replyOperation == 12,
          h.bodyOffset == data.count
        else {
          throw PairingFailure.invalidResponse
        }
        UserDefaults.standard.set(true, forKey: key)
      }
      do {
        _ = try await execute(.verify, table: baseline, bridge: bridge)
        UserDefaults.standard.set(true, forKey: registrationKey)
      } catch VerifyError.denied(let code) where !register && !registered && [0x8002, 0x8012].contains(code) {
        throw PairingFailure.authorizationRequired
      }
    }

    private func execute(_ action: OwnerBridge.Action, table: Data, bridge: OwnerBridge,
                         beforeWrite: @escaping RemoteCheck = {})
      async throws -> OwnerBridge.Response
    {
      guard try await readTable() == table else { throw PairingFailure.staleTable }
      try Task.checkCancellation()
      guard let address else { throw PairingFailure.addressUnavailable }
      let task = Task.detached { [address] in
        try await bridge.perform(ip: address, baseline: table, action: action, beforeWrite: beforeWrite)
      }
      return try await withTaskCancellationHandler(
        operation: { try await task.value }, onCancel: { task.cancel() })
    }

    func remove(_ selection: RemovalSelection, from table: Data, beforeWrite: @escaping RemoteCheck) async throws {
      let bridge = try await authenticatedInfo()
      do {
        _ = try await execute(.remove(selection), table: table, bridge: bridge) { [self] in
          guard let pairingState else { throw PairingFailure.unsupportedPrimary }
          try await pairingState.readValue()
          guard (pairingState.value as? NSNumber)?.intValue == 3 else { throw PairingFailure.primaryNotReady }
          try await beforeWrite()
        }
      }
      catch PairingFailure.rejected(let code) { throw PairingFailure.deviceStatus(.removal, code) }
    }
    func associate(_ remote: Data, with table: Data, beforeWrite: @escaping RemoteCheck) async throws -> PairingEvent? {
      if await isReverifyingUnavailableRemote() { throw PairingFailure.reverifying }
      let bridge = try await authenticatedInfo()
      do {
        let recheck: RemoteCheck = { [self] in
          guard try await readTable() == table else { throw PairingFailure.staleTable }
        }
        guard case .paired(let event) = try await execute(.pair(remote, recheck: recheck), table: table, bridge: bridge, beforeWrite: beforeWrite)
        else { throw PairingFailure.invalidResponse }
        return event
      }
      catch PairingFailure.rejected(let code) { throw PairingFailure.deviceStatus(.request, code) }
    }
    #if DEBUG
    /// Check whether this primary reports the selected live pairing ID. No peer mutation.
    public func checkSignal(_ remote: NearbySwitch, scanner: InstantSwitchScanner) async throws -> Int? {
      let (bytes, check) = try scanner.liveSelection(remote)
      return try await InstantSwitchManager.shared.exclusive(historyScope) {
        let table = try await readTable()
        let bridge = try await authenticatedInfo()
        guard case .signal(let rssi) = try await execute(.signal(bytes), table: table,
                                                        bridge: bridge, beforeWrite: check)
        else { throw PairingFailure.invalidResponse }
        return rssi
      }
    }
    #endif
  }

  extension InstantSwitchManager {
    /// Perform once with owner authorization. Grants the local Keychain identity GoIP admin access.
    public func registerController(on primary: HomeKitPrimary) async throws {
      do { try await exclusive(primary.historyScope) { try await primary.prepare(register: true) } }
      catch { throw PairingFailure.translate(error) }
    }

    /// Validate the HomeKit-selected identity, resolve its network endpoint and
    /// authenticate an existing local controller without enrolling a new one.
    /// Offer registration only for ``PairingFailure/authorizationRequired``.
    public func verifyController(on primary: HomeKitPrimary) async throws {
      do { try await exclusive(primary.historyScope) { try await primary.prepare(register: false) } }
      catch ControllerIdentity.Failure.missing where primary.registered { throw PairingFailure.keychain(nil) }
      catch { throw PairingFailure.translate(error) }
    }

    /// Read the current choices without stopping the phone scan or writing to the switch.
    public func replacementChoices(on primary: HomeKitPrimary, remote: NearbySwitch,
                                   scanner: InstantSwitchScanner) async throws -> [ReplacementChoice] {
      let (bytes, _) = try scanner.liveSelection(remote)
      return try await replacementChoices(on: primary, serviceData: bytes)
    }

    /// Empty when a slot is free or this discovery ID is already saved.
    public func replacementChoices(on primary: HomeKitPrimary, serviceData: Data) async throws -> [ReplacementChoice] {
      try await replacementChoices(on: primary as any PairingTarget, serviceData: serviceData)
    }

    /// Keep scanning until the command is ready. Supply a confirmed choice for a full switch.
    public func pair(on primary: HomeKitPrimary, remote: NearbySwitch,
                     scanner: InstantSwitchScanner, replacing choice: ReplacementChoice? = nil) async throws -> PairingReceipt {
      let (bytes, check) = try scanner.liveSelection(remote)
      defer { scanner.stop() }
      do {
        return try await pair(on: primary as any PairingTarget, endScan: { scanner.stop() },
                              serviceData: bytes, replacing: choice, beforeWrite: check)
      } catch { throw PairingFailure.translate(error) }
    }

    /// Use the current FF1D service data from the intended portable switch.
    /// A full table requires explicit selection of a saved remote.
    /// - Parameters:
    ///   - primary: The authorized wired switch. Keep the same instance for this session.
    ///   - serviceData: A fresh FF1D value from one intended portable switch.
    ///   - choice: The saved remote the user confirmed for replacement.
    /// - Returns: A receipt after independent HomeKit confirmation of the association.
    /// - Throws: ``PairingFailure``, cancellation or a system error. A failed replacement
    ///   can leave a vacancy. Never automatically retry a failed write.
    public func pair(on primary: HomeKitPrimary, serviceData: Data,
                     replacing choice: ReplacementChoice? = nil) async throws -> PairingReceipt {
      do { return try await pair(on: primary as any PairingTarget, serviceData: serviceData, replacing: choice) }
      catch { throw PairingFailure.translate(error) }
    }

    /// Extract the first six FF1D bytes. This does not classify the peripheral.
    /// Prefer ``InstantSwitchScanner`` for name filtering and freshness checks.
    public static func serviceData(in advertisement: [String: Any]) -> Data? {
      guard let fields = advertisement[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
        let bytes = fields[CBUUID(string: "FF1D")], bytes.count >= 6
      else { return nil }
      return Data(bytes.prefix(6))
    }
  }
#endif
