#if os(iOS) || targetEnvironment(macCatalyst)
import Foundation
import Testing
@testable import IDeviceKit

@MainActor private final class TestDriver: PairingDriver {
    let wall = SimulatedWall()
    let manager = InstantSwitchManager(pause: { _ in })
    let remote = NearbySwitch(id: UUID(), name: "InstantSw-123456")
    let advertisement = Data([2, 1, 2, 3, 4, 3])
    var scanState = InstantSwitchScanner.State.idle
    var devices: [NearbySwitch] = []
    var verifyError: PairingFailure?
    var registrations = 0
    var restarts = 0
    var reverifying = false
    var duringReview: (() -> Void)?

    func verify() async throws { if let verifyError { throw verifyError } }
    func register() async throws { registrations += 1 }
    func remoteSlotReport() async throws -> RemoteSlotReport {
        let table = try PeerTable(await wall.readTable())
        return RemoteSlotReport(table: table, statuses: await wall.replacementStatuses())
    }
    func isReverifyingUnavailableRemote() async -> Bool { reverifying }
    func restartForReverification() async throws { restarts += 1 }
    func startScan() { scanState = .scanning; devices = [remote] }
    func stopScan() { scanState = .idle; devices = [] }
    func replacementChoices(for remote: NearbySwitch) async throws -> [ReplacementChoice] {
        duringReview?()
        return try await manager.replacementChoices(on: wall, serviceData: advertisement)
    }
    func pair(_ remote: NearbySwitch, replacing choice: ReplacementChoice?) async throws -> PairingReceipt {
        try await manager.pair(on: wall, serviceData: advertisement, replacing: choice)
    }
    #if DEBUG
    func checkSignal(_ remote: NearbySwitch) async throws -> Int? { -66 }
    #endif
}

@MainActor struct PairingSessionTests {
    private let driver = TestDriver()
    private func device(model: String = "IDEV0008", firmware: String = "1.9.11",
                        online: Bool = true, maker: String = "iDevices LLC") -> WallDevice {
        WallDevice(id: UUID(), name: "Light", home: "Home", homeID: UUID(), room: "Office",
                   roomID: UUID(), model: model, firmware: firmware, reachable: online, manufacturer: maker)
    }

    private func review() async -> PairingSession {
        let session = PairingSession { _, _ in driver }
        await session.connect(to: device())
        session.startScan()
        await session.select(driver.remote)
        return session
    }

    @Test func inventoryFiltersWithoutContactingHome() async {
        let light = device()
        let inventory = HomeInventory(snapshot: [light, device(model: "IDEV0001"), device(firmware: "0"),
                                                device(online: false), device(maker: "Other")])
        inventory.requestAccess()
        #expect(inventory.access == .allowed)
        #expect(inventory.pairingCandidates.map(\.id) == [light.id])
        let session = PairingSession(inventory: inventory)
        await session.connect(to: light)
        #expect(session.phase == .address)
        #expect(!session.canReadSlots)
    }

    @Test func discoveryFallbackAndExplicitAuthorization() async {
        var addresses: [String?] = []
        let session = PairingSession { _, address in
            addresses.append(address)
            return driver
        }
        let light = device()
        driver.verifyError = .addressUnavailable
        await session.connect(to: light)
        await session.authorizeController()
        #expect(session.phase == .address && driver.registrations == 0)
        driver.verifyError = .authorizationRequired
        await session.connect(to: light, address: " 192.168.1.10 ")
        #expect(addresses == [nil, "192.168.1.10"])
        #expect(session.phase == .permission && driver.registrations == 0)
        await session.authorizeController()
        await session.authorizeController()
        #expect(session.phase == .prepare && driver.registrations == 1)
    }

    @Test func reviewAndReadbackDoNotPair() async throws {
        driver.wall.rows = [1, nil]
        let session = PairingSession { _, _ in driver }
        await session.connect(to: device())
        let report = try await session.remoteSlotReport()
        #expect(report.liveCount == 1)
        session.startScan()
        await session.select(driver.remote)
        #expect(session.confirmation == .pair && driver.wall.additions.isEmpty)
        await session.pair(driver.remote)
        await session.pair(driver.remote)
        #expect(session.phase == .complete && session.receipt?.slot == 2)
        #expect(driver.wall.additions == [3] && driver.wall.removed.isEmpty)
        #expect(session.devices.isEmpty)
    }

    @Test func fullSwitchRequiresAConfirmedChoice() async {
        driver.wall.rows = [1, 2]
        let session = await review()
        guard case .replace(let choices) = session.confirmation else {
            Issue.record("Expected a replacement decision")
            return
        }
        #expect(choices.map(\.slot) == [1, 2])
        await session.pair(driver.remote)
        #expect(session.phase == .failed && driver.wall.removed.isEmpty)
        let confirmed = await review()
        guard case .replace(let current) = confirmed.confirmation else {
            Issue.record("Missing choices on second review")
            return
        }
        await confirmed.pair(driver.remote, replacing: current[1])
        #expect(confirmed.phase == .complete && confirmed.receipt?.existingPairingChanged == true)
        #expect(driver.wall.removed == [2] && driver.wall.rows == [1, 3])
    }

    @Test func pairingFailureOffersRecoveryWithoutRetrying() async {
        driver.wall.rows = [1, nil]
        driver.wall.eventFailure = true
        driver.reverifying = true
        let session = await review()
        await session.pair(driver.remote)
        #expect(session.phase == .failed && session.canRescan && session.reverifying)
        #expect(driver.restarts == 0 && driver.wall.additions == [3])
        session.stopScanning()
        #expect(session.reverifying)
        await session.restartPrimary()
        await session.restartPrimary()
        #expect(session.phase == .prepare && driver.restarts == 1)
        #expect(!session.canRescan && session.message.isEmpty)
        #expect(driver.wall.additions == [3])
    }

    @Test func lostAdvertisementPreventsSubmission() async {
        let session = await review()
        driver.devices = []
        await session.pair(driver.remote)
        #expect(session.phase == .failed && session.canRescan)
        #expect(driver.wall.additions.isEmpty && driver.wall.removed.isEmpty)
        session.startScan()
        #expect(session.phase == .scan && session.confirmation == nil)
    }

    @Test func backgroundingInvalidatesAnOutstandingReview() async {
        let session = PairingSession { _, _ in driver }
        await session.connect(to: device())
        session.startScan()
        driver.duringReview = { [weak session] in session?.stopScanning() }
        await session.select(driver.remote)
        await session.pair(driver.remote)
        #expect(session.phase == .prepare && session.confirmation == nil)
        #expect(session.liveSelection == nil && driver.wall.additions.isEmpty)
    }
}
#endif
