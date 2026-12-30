#if os(iOS) || targetEnvironment(macCatalyst)
/// Keeps one scanner and one verified destination together throughout a session.
/// Tests can exercise the workflow without contacting a home or using Bluetooth.
@MainActor
protocol PairingDriver: AnyObject {
    var scanState: InstantSwitchScanner.State { get }
    var devices: [NearbySwitch] { get }
    func verify() async throws
    func register() async throws
    func remoteSlotReport() async throws -> RemoteSlotReport
    func isReverifyingUnavailableRemote() async -> Bool
    func restartForReverification() async throws
    func startScan()
    func stopScan()
    func replacementChoices(for remote: NearbySwitch) async throws -> [ReplacementChoice]
    func pair(_ remote: NearbySwitch, replacing choice: ReplacementChoice?) async throws -> PairingReceipt
    #if DEBUG
    func checkSignal(_ remote: NearbySwitch) async throws -> Int?
    #endif
}

@MainActor
final class LivePairingDriver: PairingDriver {
    private let primary: HomeKitPrimary
    private let scanner = InstantSwitchScanner()
    private let manager = InstantSwitchManager.shared

    init(primary: HomeKitPrimary) { self.primary = primary }

    var scanState: InstantSwitchScanner.State { scanner.state }
    var devices: [NearbySwitch] { scanner.devices }
    func verify() async throws { try await manager.verifyController(on: primary) }
    func register() async throws { try await manager.registerController(on: primary) }
    func remoteSlotReport() async throws -> RemoteSlotReport { try await primary.remoteSlotReport() }
    func isReverifyingUnavailableRemote() async -> Bool { await primary.isReverifyingUnavailableRemote() }
    func restartForReverification() async throws { try await primary.restartForReverification() }
    func startScan() { scanner.start() }
    func stopScan() { scanner.stop() }
    func replacementChoices(for remote: NearbySwitch) async throws -> [ReplacementChoice] {
        try await manager.replacementChoices(on: primary, remote: remote, scanner: scanner)
    }
    func pair(_ remote: NearbySwitch, replacing choice: ReplacementChoice?) async throws -> PairingReceipt {
        try await manager.pair(on: primary, remote: remote, scanner: scanner, replacing: choice)
    }
    #if DEBUG
    func checkSignal(_ remote: NearbySwitch) async throws -> Int? {
        try await primary.checkSignal(remote, scanner: scanner)
    }
    #endif
}
#endif
