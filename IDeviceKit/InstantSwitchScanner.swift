#if os(iOS) || targetEnvironment(macCatalyst)
import CoreBluetooth
import Foundation
import Observation

/// A nearby portable switch. Identity is scoped to a single continuous observation.
/// The opaque ID is suitable for list selection and is unrelated to the pairing bytes.
public struct NearbySwitch: Identifiable, Equatable, Sendable {
    /// Ephemeral selection key. A changed advertisement invalidates the old selection.
    public let id: UUID
    /// Bluetooth local name, usually InstantSw- followed by the printed suffix.
    public let name: String
}

/// Merge name and service-data reports only for the same peripheral in a short window.
/// Invalidate the selection if either identity changes, even if Core Bluetooth reuses a UUID.
struct ScanWindow {
    private struct Entry {
        var name: String?
        var bytes: Data?
        var seen = ContinuousClock.now
        var remote: NearbySwitch?
    }
    private var entries = [UUID: Entry]()
    // RelayScope rejected ambiguous FF1D values for the entire scan.
    private var firstID = [UUID: Data]()
    private var ambiguous = Set<UUID>()
    var devices: [NearbySwitch] {
        entries.values.compactMap(\.remote).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    mutating func ingest(_ peripheral: UUID, name: String?, bytes: Data?, now: ContinuousClock.Instant) {
        expire(now: now)
        guard !ambiguous.contains(peripheral) else { return }
        var entry = entries[peripheral] ?? Entry()
        if let name {
            guard name.lowercased().hasPrefix("instantsw-"), name.count > 10 else {
                entries[peripheral] = nil
                return
            }
            if let previous = entry.name, previous != name { entry = Entry() }
            entry.name = name
        }
        if let bytes {
            guard bytes.count == 6, Set(bytes) != [0], Set(bytes) != [255] else {
                entries[peripheral] = nil
                return
            }
            if let first = firstID[peripheral], first != bytes {
                ambiguous.insert(peripheral)
                entries[peripheral] = nil
                return
            }
            firstID[peripheral] = bytes
            entry.bytes = bytes
            entry.seen = now
        }
        if let name = entry.name, entry.bytes != nil, entry.remote == nil {
            entry.remote = NearbySwitch(id: UUID(), name: name)
        }
        entries[peripheral] = entry
    }

    mutating func expire(now: ContinuousClock.Instant) {
        entries = entries.filter { $0.value.seen.duration(to: now) < .seconds(10) }
    }

    mutating func data(for remote: NearbySwitch, now: ContinuousClock.Instant,
                       since: ContinuousClock.Instant? = nil) throws -> Data {
        expire(now: now)
        guard let entry = entries.values.first(where: { $0.remote == remote }),
              let bytes = entry.bytes else {
            throw PairingFailure.invalidRemote
        }
        if let since, entry.seen <= since { throw PairingFailure.invalidRemote }
        return bytes
    }
}

/// A foreground-only Bluetooth scan. Creating a scanner does not request permission.
///
/// Call ``start()`` when the user is ready. Keep scanning during selection and consume
/// one fresh observation at confirmation. Call ``stop()`` on dismissal or backgrounding.
/// No connection is made to a peripheral and no advertisement is written to disk.
@MainActor @Observable
public final class InstantSwitchScanner: NSObject {
    /// Bluetooth availability and progress for the current attempt.
    public enum State: Equatable, Sendable {
        /// No active scan.
        case idle
        /// Waiting for the Bluetooth radio or the permission prompt.
        case starting
        /// Receiving advertisements for up to 60 seconds.
        case scanning
        /// The system denied Bluetooth access.
        case denied
        /// Turn Bluetooth on before retrying.
        case poweredOff
        /// This device lacks a usable Bluetooth central, including some simulators.
        case unsupported
        /// The scan window closed. Start a fresh scan.
        case expired
    }

    /// Observable radio and permission state.
    public private(set) var state = State.idle
    /// Fresh candidates sorted by their local names.
    public private(set) var devices = [NearbySwitch]()
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var window = ScanWindow()

    /// Create an idle scanner on the main actor.
    public override init() { super.init() }

    /// Discard the previous scan and request Bluetooth access if necessary.
    public func start() {
        stop()
        state = .starting
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    /// Discard all observations. It is safe to call this more than once.
    public func stop() {
        timer?.cancel()
        central?.delegate = nil
        if central?.isScanning == true { central?.stopScan() }
        central = nil
        window = ScanWindow()
        devices = []
        state = .idle
    }

    /// End the scan and return the selected FF1D bytes for immediate pairing.
    /// - Throws: ``PairingFailure/invalidRemote`` if selection changed or the last report is ten seconds old.
    public func consume(_ remote: NearbySwitch) throws -> Data {
        defer { stop() }
        return try window.data(for: remote, now: .now)
    }

    func liveSelection(_ remote: NearbySwitch) throws -> (Data, RemoteCheck) {
        let tap = ContinuousClock.now
        let selected = try window.data(for: remote, now: tap)
        // Require a service-data report after confirmation, not a cached name.
        // Recheck on the main actor after the Wi-Fi verification finishes.
        return (selected, { [weak self] in
            guard let self else { throw PairingFailure.invalidRemote }
            let deadline = ContinuousClock.now + .seconds(4)
            while self.state == .scanning && ContinuousClock.now < deadline {
                try Task.checkCancellation()
                let now = ContinuousClock.now
                guard try self.window.data(for: remote, now: now) == selected else {
                    throw PairingFailure.invalidRemote
                }
                let cutoff = max(tap, now - .seconds(3))
                if (try? self.window.data(for: remote, now: now, since: cutoff)) == selected { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw PairingFailure.invalidRemote
        })
    }
}

extension InstantSwitchScanner: @preconcurrency CBCentralManagerDelegate {
    /// Receives radio state changes on the main queue.
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === self.central else { return }
        switch central.state {
        case .unknown, .resetting: state = .starting
        case .poweredOn:
            guard !central.isScanning else { return }
            state = .scanning
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
            timer?.cancel()
            timer = Task { [weak self] in
                for _ in 0..<60 {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self else { return }
                    window.expire(now: .now)
                    devices = window.devices
                }
                self?.stop()
                self?.state = .expired
            }
        case .poweredOff: stop(); state = .poweredOff
        case .unauthorized: stop(); state = .denied
        default: stop(); state = .unsupported
        }
    }

    /// Combines split advertisements on this scan only. Unrelated products are discarded.
    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === self.central, state == .scanning else { return }
        let bytes = InstantSwitchManager.serviceData(in: advertisementData)
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        guard bytes != nil || name != nil else { return }
        window.ingest(peripheral.identifier, name: name, bytes: bytes, now: .now)
        let updated = window.devices
        if updated != devices { devices = updated }
    }
}
#endif
