import Foundation
import IDeviceKit

extension HomeInventory {
    var rooms: [DeviceRoom] { DeviceRoom.group(devices) }
    var candidateRooms: [DeviceRoom] { DeviceRoom.group(pairingCandidates) }

    static func forReferenceApp() -> HomeInventory {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SampleRooms") {
            return HomeInventory(snapshot: WallDevice.samples)
        }
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return HomeInventory(snapshot: [])
        }
        #endif
        return HomeInventory()
    }
}

struct DeviceRoom: Identifiable {
    struct ID: Hashable { let home: UUID; let room: UUID }
    let id: ID
    let title: String
    let devices: [WallDevice]

    static func group(_ devices: [WallDevice]) -> [DeviceRoom] {
        let multipleHomes = Set(devices.map(\.homeID)).count > 1
        let grouped = Dictionary(grouping: devices) { ID(home: $0.homeID, room: $0.roomID) }
        return grouped.compactMap { key, values -> DeviceRoom? in
            guard let first = values.first else { return nil }
            let label = multipleHomes ? "\(first.home) · \(first.room)" : first.room
            return DeviceRoom(id: key, title: label, devices: values.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

#if DEBUG
extension WallDevice {
    /// In-memory rows for previews and UI automation. Never attached to a Home manager.
    static var samples: [WallDevice] {
        let home = UUID(), kitchen = UUID(), office = UUID()
        func sample(_ name: String, room: String, online: Bool = true, supported: Bool = true) -> WallDevice {
            WallDevice(id: UUID(), name: name, home: "Home", homeID: home, room: room,
                       roomID: room == "Kitchen" ? kitchen : office,
                       model: supported ? HomeKitPrimary.supportedModel : "IDEV0001",
                       firmware: supported ? HomeKitPrimary.supportedFirmware : nil,
                       reachable: online, manufacturer: "iDevices LLC")
        }
        return [sample("Table lights", room: "Kitchen"), sample("Pendants", room: "Kitchen"),
                sample("Desk lamp", room: "Office", supported: false), sample("Overhead", room: "Office", online: false)]
    }
}
#endif
