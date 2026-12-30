#if os(iOS) || targetEnvironment(macCatalyst)
import Foundation
import Observation

/// Coordinates one user-driven pairing attempt. Observing a device never starts a write.
@MainActor @Observable
public final class PairingSession {
    public enum Phase: Sendable {
        case choose, connecting, address, permission, authorizing, prepare, restarting
        case scan, review, pairing, complete, failed

        public var working: Bool {
            self == .connecting || self == .authorizing || self == .pairing || self == .restarting
        }
    }

    public private(set) var phase = Phase.choose
    public private(set) var target: WallDevice?
    public private(set) var message = ""
    public private(set) var canRescan = false
    public private(set) var reverifying = false
    public private(set) var receipt: PairingReceipt?
    /// The action the host can present in the review phase.
    public enum Confirmation: Equatable, Sendable {
        case pair
        case replace([ReplacementChoice])
    }

    private var selected: NearbySwitch?
    /// Nil until a fresh read determines which confirmation is needed.
    public private(set) var confirmation: Confirmation?
    public var scanState: InstantSwitchScanner.State { driver?.scanState ?? .idle }
    public var devices: [NearbySwitch] { driver?.devices ?? [] }
    public var liveSelection: NearbySwitch? {
        guard let selected, devices.contains(selected) else { return nil }
        return selected
    }
    public var canReadSlots: Bool { driver != nil && (phase == .prepare || phase == .failed) }
    public private(set) var checkingSignal = false
    #if DEBUG
    public private(set) var signalMessage = ""
    #endif

    private let resolve: (WallDevice, String?) throws -> any PairingDriver
    private var driver: (any PairingDriver)?
    private var attempt = 0

    public init(inventory: HomeInventory) {
        resolve = { device, address in
            let primary = try inventory.primary(for: device, address: address)
            return LivePairingDriver(primary: primary)
        }
    }

    init(resolve: @escaping (WallDevice, String?) throws -> any PairingDriver) {
        self.resolve = resolve
    }

    /// Verify existing access. Enrollment requires a separate explicit approval.
    public func connect(to device: WallDevice, address: String? = nil) async {
        guard phase == .choose || phase == .address else { return }
        target = device
        phase = .connecting
        message = ""
        driver = nil
        do {
            let client = try resolve(device, address?.trimmingCharacters(in: .whitespacesAndNewlines))
            driver = client
            try await client.verify()
            phase = .prepare
        } catch PairingFailure.authorizationRequired where driver != nil {
            phase = .permission
        } catch let issue as PairingFailure where [.addressUnavailable, .timedOut, .unreachable, .identityMismatch].contains(issue) {
            message = issue.localizedDescription
            phase = .address
        } catch { fail(error) }
    }

    /// Grants persistent administrator access. Call only after the owner agrees.
    public func authorizeController() async {
        guard phase == .permission, let driver else { return }
        phase = .authorizing
        do {
            try await driver.register()
            phase = .prepare
        } catch { fail(error) }
    }

    public func remoteSlotReport() async throws -> RemoteSlotReport {
        guard canReadSlots, let driver else { throw PairingFailure.busy }
        return try await driver.remoteSlotReport()
    }

    public func checkReverification() async {
        guard phase == .prepare || (phase == .failed && canRescan), let driver else { return }
        let current = attempt
        let pending = await driver.isReverifyingUnavailableRemote()
        guard current == attempt, !Task.isCancelled, phase == .prepare || phase == .failed else { return }
        reverifying = pending
    }

    /// Call only after confirming a brief interruption with the owner.
    public func restartPrimary() async {
        guard phase == .prepare || phase == .failed, reverifying, let driver else { return }
        phase = .restarting
        canRescan = false
        message = ""
        endScan()
        do {
            try await driver.restartForReverification()
            phase = .prepare
        } catch { fail(error) }
    }

    public func startScan() {
        guard let driver, !checkingSignal,
              phase == .prepare || phase == .review || (phase == .failed && canRescan) else { return }
        endScan()
        canRescan = false
        message = ""
        phase = .scan
        driver.startScan()
    }

    /// Stop scanning on dismissal or backgrounding. Never replay an interrupted request.
    public func stopScanning() {
        guard phase == .scan || phase == .review || phase == .pairing else { return }
        endScan()
        if phase == .scan || phase == .review { phase = .prepare }
    }

    private func endScan() {
        attempt += 1
        driver?.stopScan()
        selected = nil
        confirmation = nil
        reverifying = false
        #if DEBUG
        signalMessage = ""
        checkingSignal = false
        #endif
    }

    /// Review current slots without submitting a pairing or removal request.
    public func select(_ remote: NearbySwitch) async {
        guard phase == .scan, devices.contains(remote), let driver else { return }
        let current = attempt
        selected = remote
        phase = .review
        do {
            let options = try await driver.replacementChoices(for: remote)
            guard current == attempt, phase == .review else { return }
            confirmation = options.isEmpty ? .pair : .replace(options)
        } catch {
            guard current == attempt, phase == .review else { return }
            fail(error)
        }
    }

    /// Submit only after confirmation. A full switch requires a choice from this review.
    public func pair(_ remote: NearbySwitch, replacing choice: ReplacementChoice? = nil) async {
        guard phase == .review, !checkingSignal, selected == remote, let confirmation, let driver else { return }
        guard liveSelection == remote else { fail(PairingFailure.invalidRemote); return }
        switch (confirmation, choice) {
        case (.pair, nil): break
        case (.replace(let options), let choice?) where options.contains(choice): break
        case (.replace, nil): fail(PairingFailure.replacementRequired); return
        default: fail(PairingFailure.staleTable); return
        }
        phase = .pairing
        do {
            receipt = try await driver.pair(remote, replacing: choice)
            endScan()
            phase = .complete
        } catch {
            let issue = error as? PairingFailure
            let check = issue == .deviceStatus(.result, 0x8011) || issue == .reverifying
            let pending = check ? await driver.isReverifyingUnavailableRemote() : false
            fail(error)
            reverifying = pending
        }
    }

    public func reset() {
        guard !phase.working, !checkingSignal else { return }
        endScan()
        driver = nil
        target = nil
        receipt = nil
        message = ""
        canRescan = false
        phase = .choose
    }

    private func fail(_ error: Error) {
        endScan()
        let issue = error as? PairingFailure
        canRescan = (phase == .review && issue == .invalidRemote)
            || (phase == .pairing && issue?.suggestsRescan == true)
        message = error.localizedDescription
        #if DEBUG
        if case let .deviceStatus(operation, code) = error as? PairingFailure {
            print("[IDeviceKit] \(operation.rawValue) · 0x\(String(code, radix: 16, uppercase: true))")
        }
        #endif
        phase = .failed
    }

    #if DEBUG
    public func checkSignal() async {
        guard phase == .review, let driver, let remote = liveSelection,
              confirmation != nil, !checkingSignal else { return }
        let current = attempt
        checkingSignal = true
        signalMessage = ""
        let result: String
        do {
            if let rssi = try await driver.checkSignal(remote) {
                result = "The wall switch saw this remote at \(rssi) dBm."
            } else {
                result = "The wall switch reported no match during the scan."
            }
        } catch PairingFailure.rejected(let code) {
            result = "Signal check declined (0x\(String(code, radix: 16)))."
        } catch PairingFailure.invalidRemote {
            result = "The phone lost the current advertisement. Scan again."
        } catch PairingFailure.timedOut {
            result = "The wall switch didn’t confirm the signal check in time."
        } catch PairingFailure.invalidResponse {
            result = "The wall switch sent an unrecognized signal report."
        } catch {
            result = "Signal check inconclusive. Scan again if the remote is still flashing blue."
        }
        guard attempt == current else { return }
        checkingSignal = false
        signalMessage = result
        print("[IDeviceKit] \(result)")
    }
    #endif
}
#endif
