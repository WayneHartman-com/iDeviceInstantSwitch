import Foundation
import Testing
import IDeviceKit
@testable import InstantSwitch

@MainActor struct InstantSwitchTests {
    @Test func roomAndHomeIdentity() {
        let room = UUID(), home = UUID()
        func device(_ name: String, _ house: UUID) -> WallDevice {
            WallDevice(id: UUID(), name: name, home: house == home ? "A" : "B", homeID: house,
                       room: "Kitchen", roomID: room, model: "IDEV0008", firmware: "1.9.11",
                       reachable: true, manufacturer: "iDevices LLC")
        }
        let rows = DeviceRoom.group([device("Lamp 11", home), device("Lamp 2", home), device("Light", UUID())])
        #expect(rows.map(\.title) == ["A · Kitchen", "B · Kitchen"])
        #expect(rows.first?.devices.map(\.name) == ["Lamp 2", "Lamp 11"])
    }
    @Test func emptyAndFilteredRooms() {
        #expect(DeviceRoom.group([]).isEmpty)
        #if DEBUG
        let rooms = HomeInventory(snapshot: WallDevice.samples).candidateRooms
        #expect(rooms.map(\.title) == ["Kitchen"])
        #expect(rooms.first?.devices.count == 2)
        #endif
    }
}
