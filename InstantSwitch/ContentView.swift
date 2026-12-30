import SwiftUI
import IDeviceKit

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var home = HomeInventory.forReferenceApp()
    @State private var adding = false

    var body: some View {
        NavigationStack {
            Group {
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
                    if home.rooms.isEmpty {
                        ContentUnavailableView("No iDevices found", systemImage: "house",
                            description: Text("Add your wired iDevices product in Apple Home first."))
                    } else {
                        List {
                            ForEach(home.rooms) { room in
                                Section(room.title) {
                                    ForEach(room.devices) { device in DeviceRow(device: device) }
                                }
                            }
                        }
                        .refreshable { home.refresh() }
                    }
                @unknown default:
                    ContentUnavailableView("Home unavailable", systemImage: "house")
                }
            }
            .navigationTitle("iDevices")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Add Instant Switch", systemImage: "lightswitch.on") { adding = true }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    .accessibilityIdentifier("addMenu")
                    .disabled(home.access != .allowed)
                }
            }
            .sheet(isPresented: $adding) { PairingSheet(home: home) }
        }
        .task { home.requestAccess() }
        .onChange(of: phase) { _, next in if next == .active { home.refresh() } }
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
                Text(device.name).font(.headline).foregroundStyle(.primary)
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
