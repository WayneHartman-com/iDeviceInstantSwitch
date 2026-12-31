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
        let other = UUID()
        let inventory = HomeInventory(snapshot: [device("Lamp 11", home), device("A · Lamp 2", home), device("Light", other)])
        let homes = inventory.deviceHomes
        #expect(homes.map(\.name) == ["A", "B"])
        #expect(homes.flatMap(\.rooms).map(\.title) == ["Kitchen", "Kitchen"])
        #expect(homes.first?.rooms.first?.devices.map(\.displayName) == ["Lamp 2", "Lamp 11"])
        #expect(inventory.candidateRooms(in: other).flatMap(\.devices).map(\.name) == ["Light"])
        #expect(inventory.candidateRooms(in: UUID()).isEmpty)
    }

    @Test func displayNamesPreserveOriginalHomeKitValues() {
        let home = UUID(), room = UUID()
        func device(_ name: String) -> WallDevice {
            WallDevice(id: UUID(), name: name, home: "Cabin", homeID: home, room: "Den", roomID: room,
                       model: "IDEV0008", firmware: "1.9.11", reachable: true, manufacturer: "iDevices LLC")
        }
        for name in ["Cabin · Porch", "CABIN: Porch", "Cabin – Porch", "Cabin Porch"] {
            let entry = device(name)
            #expect(entry.displayName == "Porch")
            #expect(entry.name == name)
        }
        for name in ["Cabin", "Cabin · ", "Cabinet lighting", "Outside Cabin", "Porch"] {
            #expect(device(name).displayName == name)
        }
        #expect(DeviceHome.group([device("Lamp"), device("Lamp 2")]).count == 1)
    }
    @Test func emptyAndFilteredRooms() {
        #expect(DeviceRoom.group([]).isEmpty)
        #if DEBUG
        let inventory = HomeInventory(snapshot: WallDevice.samples)
        let rooms = inventory.candidateRooms(in: inventory.devices[0].homeID)
        #expect(rooms.map(\.title) == ["Kitchen"])
        #expect(rooms.first?.devices.count == 2)
        #endif
    }
}
