import Foundation
import IDeviceKit

extension HomeInventory {
    var deviceHomes: [DeviceHome] { DeviceHome.group(devices) }

    func candidateRooms(in homeID: UUID) -> [DeviceRoom] {
        DeviceRoom.group(pairingCandidates.filter { $0.homeID == homeID })
    }

    static func forReferenceApp() -> HomeInventory {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SampleHomes") {
            return HomeInventory(snapshot: WallDevice.samples + WallDevice.cabinSamples)
        }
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

struct DeviceHome: Identifiable {
    let id: UUID
    let name: String
    let rooms: [DeviceRoom]

    static func group(_ devices: [WallDevice]) -> [DeviceHome] {
        Dictionary(grouping: devices, by: \.homeID).compactMap { id, devices -> DeviceHome? in
            guard let first = devices.first else { return nil }
            return DeviceHome(id: id, name: first.home, rooms: DeviceRoom.group(devices))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }
}

extension WallDevice {
    /// Shorten a leading home label only for display. Keep the HomeKit name and IDs intact.
    var displayName: String {
        let prefix = home.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty, let match = name.range(of: prefix, options: [.anchored, .caseInsensitive])
        else { return name }
        let remainder = name[match.upperBound...]
        let separators = "·•:–—-/"
        guard let first = remainder.first, first.isWhitespace || separators.contains(first) else { return name }
        let short = remainder.drop(while: { $0.isWhitespace || separators.contains($0) })
        return short.isEmpty ? name : String(short)
    }
}

struct DeviceRoom: Identifiable {
    let id: UUID
    let title: String
    let devices: [WallDevice]

    static func group(_ devices: [WallDevice]) -> [DeviceRoom] {
        let grouped = Dictionary(grouping: devices, by: \.roomID)
        return grouped.compactMap { key, values -> DeviceRoom? in
            guard let first = values.first else { return nil }
            return DeviceRoom(id: key, title: first.room, devices: values.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            })
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}

#if DEBUG
extension WallDevice {
    static var cabinSamples: [WallDevice] {
        let home = UUID(), room = UUID()
        return ["Cabin · Island lights", "Cabin – Sink light"].map {
            WallDevice(id: UUID(), name: $0, home: "Cabin", homeID: home, room: "Kitchen", roomID: room,
                       model: HomeKitPrimary.supportedModel, firmware: HomeKitPrimary.supportedFirmware,
                       reachable: true, manufacturer: "iDevices LLC")
        }
    }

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
