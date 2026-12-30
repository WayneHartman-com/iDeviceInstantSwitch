#if os(iOS) || targetEnvironment(macCatalyst)
import Foundation
import HomeKit
import Observation

/// An inventory entry. Before connecting, the inventory resolves both IDs again in Apple Home.
public struct WallDevice: Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let home: String
    public let homeID: UUID
    public let room: String
    public let roomID: UUID
    public let model: String
    public let firmware: String?
    public let reachable: Bool
    public let supported: Bool
    public var eligible: Bool { reachable && supported }
    public var isWallSwitch: Bool { model == HomeKitPrimary.supportedModel }

    public init(id: UUID, name: String, home: String, homeID: UUID, room: String, roomID: UUID,
                model: String, firmware: String?, reachable: Bool, manufacturer: String?) {
        self.id = id
        self.name = name
        self.home = home
        self.homeID = homeID
        self.room = room
        self.roomID = roomID
        self.model = model
        self.firmware = firmware
        self.reachable = reachable
        supported = HomeKitPrimary.supports(model: model, manufacturer: manufacturer, firmware: firmware)
    }

    static func isIDevice(manufacturer: String?, model: String?) -> Bool {
        manufacturer?.lowercased().hasPrefix("idevices") == true || model?.hasPrefix("IDEV") == true
    }
}

/// Retain one inventory and request Home access when the host is ready.
@MainActor @Observable
public final class HomeInventory: NSObject {
    public enum Access: Sendable { case waiting, allowed, denied, restricted }
    public private(set) var access = Access.waiting
    public private(set) var devices = [WallDevice]()
    public var pairingCandidates: [WallDevice] { devices.filter(\.eligible) }
    @ObservationIgnored private var manager: HMHomeManager?
    @ObservationIgnored private var loaded = false
    private let isSnapshot: Bool

    public override init() {
        isSnapshot = false
        super.init()
    }

    /// A read-only inventory for previews and tests. It never requests access or connects to hardware.
    public init(snapshot: [WallDevice]) {
        isSnapshot = true
        super.init()
        devices = snapshot
        access = .allowed
    }

    public func requestAccess() {
        guard !isSnapshot else { return }
        if manager == nil {
            manager = HMHomeManager()
            manager?.delegate = self
        }
        refresh()
    }

    public func refresh() {
        guard let manager else { return }
        let status = manager.authorizationStatus
        if status.contains(.restricted) { access = .restricted }
        else if status.contains(.authorized) { access = loaded ? .allowed : .waiting }
        else { access = status.contains(.determined) ? .denied : .waiting }
        guard access == .allowed else { devices = []; return }

        var devices = [WallDevice]()
        for home in manager.homes {
            home.delegate = self
            for accessory in home.accessories {
                accessory.delegate = self
                guard WallDevice.isIDevice(manufacturer: accessory.manufacturer, model: accessory.model) else { continue }
                let room = accessory.room ?? home.roomForEntireHome()
                devices.append(WallDevice(id: accessory.uniqueIdentifier, name: accessory.name,
                    home: home.name, homeID: home.uniqueIdentifier, room: room.name, roomID: room.uniqueIdentifier,
                    model: accessory.model ?? "iDevices", firmware: accessory.firmwareVersion,
                    reachable: accessory.isReachable, manufacturer: accessory.manufacturer))
            }
        }
        self.devices = devices
    }

    func primary(for device: WallDevice, address: String?) throws -> HomeKitPrimary {
        guard access == .allowed, device.eligible,
              let home = manager?.homes.first(where: { $0.uniqueIdentifier == device.homeID }),
              let current = home.accessories.first(where: { $0.uniqueIdentifier == device.id }),
              current.isReachable else { throw PairingFailure.unreachable }
        return try HomeKitPrimary(accessory: current, address: address)
    }
}

extension HomeInventory: @preconcurrency HMHomeManagerDelegate, @preconcurrency HMHomeDelegate, @preconcurrency HMAccessoryDelegate {
    public func homeManagerDidUpdateHomes(_ manager: HMHomeManager) { loaded = true; refresh() }
    public func homeManager(_ manager: HMHomeManager, didUpdate status: HMHomeManagerAuthorizationStatus) { refresh() }
    public func homeDidUpdateName(_ home: HMHome) { refresh() }
    public func home(_ home: HMHome, didAdd accessory: HMAccessory) { refresh() }
    public func home(_ home: HMHome, didRemove accessory: HMAccessory) { refresh() }
    public func home(_ home: HMHome, didUpdateNameFor room: HMRoom) { refresh() }
    public func home(_ home: HMHome, didUpdate room: HMRoom, for accessory: HMAccessory) { refresh() }
    public func accessoryDidUpdateName(_ accessory: HMAccessory) { refresh() }
    public func accessoryDidUpdateReachability(_ accessory: HMAccessory) { refresh() }
    public func accessoryDidUpdateServices(_ accessory: HMAccessory) { refresh() }
}

#endif
