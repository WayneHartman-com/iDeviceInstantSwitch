import SwiftUI
import IDeviceKit

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var home = HomeInventory.forReferenceApp()
    @State private var selectedHomeID: UUID?
    @State private var pairingHome: DeviceHome?

    var body: some View {
        let homes = home.deviceHomes
        Group {
            if home.access == .allowed, let first = homes.first {
                if homes.count == 1 {
                    deviceList(first)
                } else {
                    let selection = Binding<UUID>(
                        get: { homes.first { $0.id == selectedHomeID }?.id ?? first.id },
                        set: { selectedHomeID = $0 }
                    )
                    TabView(selection: selection) {
                        ForEach(homes) { house in
                            Tab(house.name, systemImage: "house", value: house.id) {
                                deviceList(house)
                            }
                        }
                    }
                }
            } else {
                NavigationStack {
                    inventoryStatus
                        .navigationTitle("iDevices")
                }
            }
        }
        .sheet(item: $pairingHome) { house in
            PairingSheet(home: home, homeID: house.id)
        }
        .task { home.requestAccess() }
        .onChange(of: phase) { _, next in if next == .active { home.refresh() } }
        .onChange(of: homes.map(\.id), initial: true) { _, ids in
            if !ids.contains(where: { $0 == selectedHomeID }) { selectedHomeID = ids.first }
        }
    }

    private func deviceList(_ house: DeviceHome) -> some View {
        NavigationStack {
            List {
                ForEach(house.rooms) { room in
                    Section(room.title) {
                        ForEach(room.devices) { device in DeviceRow(device: device) }
                    }
                }
            }
            .refreshable { home.refresh() }
            .navigationTitle("iDevices")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add Instant Switch", systemImage: "lightswitch.on") { pairingHome = house }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addMenu")
                }
            }
        }
    }

    @ViewBuilder private var inventoryStatus: some View {
        switch home.access {
        case .waiting:
            ProgressView("Loading Apple Home…")
        case .denied, .restricted:
            ContentUnavailableView {
                Label("Home access required", systemImage: "house.badge.exclamationmark")
            } description: {
                Text(home.access == .restricted
                     ? "Home access is restricted on this device."
                     : "Allow Home access in Settings to see your iDevices by room.")
            } actions: {
                if home.access == .denied { SettingsLinkButton() }
                Button("Check Again") { home.requestAccess() }
            }
        case .allowed:
            ContentUnavailableView("No iDevices found", systemImage: "house",
                description: Text("Add your wired iDevices product in Apple Home first."))
        @unknown default:
            ContentUnavailableView("Home unavailable", systemImage: "house")
        }
    }
}

struct SettingsLinkButton: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        }
    }
}

struct DeviceRow: View {
    let device: WallDevice
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: device.isWallSwitch ? "lightswitch.on" : "powerplug")
                .font(.title2)
                .foregroundStyle(device.eligible ? Color.teal : .secondary)
                .frame(width: 42, height: 42)
                .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(device.displayName).font(.headline).foregroundStyle(.primary)
                Text(device.supported ? "Wall Switch" : "\(device.model) · Pairing unavailable")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            if !device.reachable {
                Label("Offline", systemImage: "wifi.slash").font(.caption).foregroundStyle(.secondary)
            } else if device.supported {
                Text("Available").font(.caption.weight(.medium)).foregroundStyle(.teal)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}
