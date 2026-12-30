import Foundation
import Testing
@testable import IDeviceKit

#if os(iOS) || targetEnvironment(macCatalyst)
import CoreBluetooth

struct IDeviceKitTests {
    private let first = Data([2, 3, 4, 5, 6, 7])
    private let second = Data([7, 6, 5, 4, 3, 2])

    @Test func fragmentsAreScopedAndExpire() throws {
        var scan = ScanWindow()
        let a = UUID(), b = UUID(), now = ContinuousClock.now
        scan.ingest(a, name: "InstantSw-111111", bytes: nil, now: now)
        scan.ingest(b, name: nil, bytes: first, now: now)
        #expect(scan.devices.isEmpty)
        scan.ingest(a, name: nil, bytes: second, now: now)
        let picked = try #require(scan.devices.first)
        #expect(try scan.data(for: picked, now: now + .seconds(9)) == second)
        #expect(throws: PairingFailure.invalidRemote) { try scan.data(for: picked, now: now + .seconds(10)) }
    }

    @Test func changedTokenInvalidatesSelection() throws {
        let id = UUID()
        var scan = ScanWindow()
        scan.ingest(id, name: "WallSwitch-001122", bytes: first, now: .now)
        #expect(scan.devices.isEmpty)
        scan.ingest(id, name: "InstantSw-001122", bytes: first, now: .now)
        let picked = try #require(scan.devices.first)
        scan.ingest(id, name: nil, bytes: second, now: .now)
        #expect(throws: PairingFailure.invalidRemote) { try scan.data(for: picked, now: .now) }
        #expect(scan.devices.isEmpty)
        scan.ingest(id, name: "InstantSw-001122", bytes: second, now: .now)
        #expect(scan.devices.isEmpty)
        scan = ScanWindow()
        scan.ingest(id, name: "InstantSw-001122", bytes: second, now: .now)
        #expect(scan.devices.count == 1)
        scan.ingest(id, name: nil, bytes: Data(repeating: 0xff, count: 6), now: .now)
        #expect(scan.devices.isEmpty)
    }

    @Test func confirmationNeedsFreshServiceData() throws {
        var scan = ScanWindow()
        let id = UUID(), tap = ContinuousClock.now, later = tap + .seconds(1)
        scan.ingest(id, name: "InstantSw-123456", bytes: first, now: tap)
        let picked = try #require(scan.devices.first)
        scan.ingest(id, name: picked.name, bytes: nil, now: later)
        #expect(throws: PairingFailure.invalidRemote) {
            try scan.data(for: picked, now: later, since: tap)
        }
        scan.ingest(id, name: nil, bytes: first, now: later)
        #expect(try scan.data(for: picked, now: later, since: tap) == first)
    }

    @MainActor @Test func extractsOnlyServiceValue() {
        let data = [CBUUID(string: "FF1D"): first + Data([42])]
        #expect(InstantSwitchManager.serviceData(in: [CBAdvertisementDataServiceDataKey: data]) == first)
        #expect(InstantSwitchManager.serviceData(in: [:]) == nil)
    }
}
#endif

@Test func vendorDiagnosticsRetainRawCodes() {
    for code: Int64 in [0, 0x8013, 0x8015, 0x8018, 0x88ff] {
        #expect(MasterPairing.Outcome(result: code).code == UInt64(code))
    }
    #expect(PairingFailure.rejected(0x8002).localizedDescription.contains("ACCESS_DENIED"))
    #expect(PairingFailure.rejected(0x88ff).localizedDescription.contains("0x88FF"))
    #expect(PairingFailure.translate(ControllerIdentity.Failure.missing) as? PairingFailure == .authorizationRequired)
    #expect(PairingFailure.translate(VerifyError.badSignature) as? PairingFailure == .identityMismatch)
}
