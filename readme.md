# IDeviceKit and InstantSwitch

**IDeviceKit** is a Swift framework for pairing a battery-powered iDevices Instant Switch with a wired iDevices Wall Switch already in Apple Home. It handles discovery, controller authorization, Bluetooth scanning, pairing, replacement, and verification on the local network.

**InstantSwitch is a SwiftUI reference implementation.** It shows how to present the devices, ask for confirmation, and display progress and recovery options. To add pairing to your own app, embed `IDeviceKit.framework`. You can use it without any source files from the `InstantSwitch` app.

This project began when the original iDevices app stopped initiating new pairings on iOS 26. Reverse engineering the local pairing protocol made it possible to keep using existing hardware without the discontinued app.

## Try the reference app

1. Open `InstantSwitch.xcodeproj` in Xcode and select the **InstantSwitch** scheme. Configure signing for your team and a bundle identifier with HomeKit enabled.
2. Run on a physical iPhone or iPad with iOS or iPadOS 18 or later. Allow Home, Bluetooth, and local network access when prompted.
3. Choose **+ → Add Instant Switch** and select the wired switch. If asked, review the authorization prompt before granting access.
4. Place the portable switch near the wired switch. When its light flashes blue, scan and select it by name. Review the saved remotes, confirm the intended action, and test each paddle afterward.

The framework currently accepts the **IDEV0008 Wall Switch running firmware 1.9.11**. The host device must be able to reach the switch on TCP port 50008. Access through a remote Home hub alone is insufficient.

## Use IDeviceKit in your app

### Configure the host target

Add `InstantSwitch.xcodeproj` to your workspace. Link the **IDeviceKit** framework product to your app target and choose **Embed & Sign**. The framework targets iOS 18 and supports Mac Catalyst. Enable the HomeKit capability for your app and supply the following entries in its Info.plist.

| Key | What to provide |
| --- | --- |
| `NSHomeKitUsageDescription` | Explain how the app finds and accesses the user's wall switches. |
| `NSBluetoothAlwaysUsageDescription` | Explain how the app finds nearby portable switches. |
| `NSLocalNetworkUsageDescription` | Explain why the app connects directly to a wall switch. |
| `NSBonjourServices` | An array containing `_hap._tcp` for local discovery. |

See the sample [Info.plist](Configuration/Info.plist) and [HomeKit entitlement](Configuration/InstantSwitch.entitlements). For a sandboxed Mac Catalyst host, also enable outgoing network connections and Bluetooth.

### Start a pairing session

Keep a `HomeInventory` for the lifetime of your device list and create a `PairingSession` for each setup flow. Both are observable on the main actor. The example below covers the usual path for a controller that already has access and a switch with a free slot. It stops for decisions that require additional approval.

```swift
import IDeviceKit
import SwiftUI

struct AddRemote: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var home: HomeInventory
    @State private var session: PairingSession

    init() {
        let inventory = HomeInventory()
        _home = State(initialValue: inventory)
        _session = State(initialValue: PairingSession(inventory: inventory))
    }

    var body: some View {
        List {
            switch session.phase {
            case .choose:
                ForEach(home.pairingCandidates) { device in
                    Button("\(device.home) · \(device.room) · \(device.name)") {
                        Task { await session.connect(to: device) }
                    }
                }
            case .permission:
                Text("Controller authorization required.")
            case .prepare:
                Button("Scan for a flashing remote") { session.startScan() }
            case .scan:
                ForEach(session.devices) { remote in
                    Button(remote.name) { Task { await session.select(remote) } }
                }
            case .review:
                if let remote = session.liveSelection {
                    switch session.confirmation {
                    case .pair:
                        Button("Pair \(remote.name)") { Task { await session.pair(remote) } }
                    case .replace:
                        Text("Both slots are full. Review the saved remotes.")
                    case nil:
                        ProgressView("Reading saved remotes…")
                    @unknown default:
                        Text("Unknown pairing action.")
                    }
                } else {
                    Button("Scan again") { session.startScan() }
                }
            case .complete:
                Text("Pairing confirmed. Test the paddles.")
            case .address, .failed:
                Text(session.message)
            default:
                ProgressView()
            }
        }
        .task { home.requestAccess() }
        .onDisappear { session.stopScanning() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.stopScanning() }
        }
    }
}
```

### Handle decisions and recovery

The full [pairing sheet](InstantSwitch/PairingSheet.swift) shows how to present each decision. Discovery and selection never submit a pairing request.

| Session state | Host action |
| --- | --- |
| Home or Bluetooth unavailable | Observe `home.access` and `session.scanState` to explain permissions, disabled Bluetooth, or an expired scan. |
| `.address` | Retry `await session.connect(to: device, address: ip)` with the selected switch's private IPv4 address. The framework still verifies its identity. |
| `.permission` | Explain that registration grants this app **persistent administrator access** to the selected switch. Call `await session.authorizeController()` only after approval. Canceling later leaves that access in place. |
| `.review` with `.replace(let choices)` | Display each choice's slot, ID suffixes, and status. After the user confirms one choice, call `await session.pair(remote, replacing: choice)`. Removal can succeed even if the new pairing fails. |
| `.complete` | Read `session.receipt` for the actual slot, whether the remote was already paired, and whether an existing pairing changed. |
| `.failed` | Show `session.message`. When `session.canReadSlots` is true, use `try await session.remoteSlotReport()` to inspect both slots without changing them. Offer a new scan when `session.canRescan` is true. |

Keep scanning during review. The framework rechecks the selected advertisement before writing. Never automatically retry a removal, registration, restart, or pairing request.

If your app already manages HomeKit accessories, you can use `HomeKitPrimary`, `InstantSwitchScanner`, and `InstantSwitchManager` directly. The [framework guide](IDeviceKit/IDeviceKit.docc/IDeviceKit.md) covers those APIs. See the [error reference](IDeviceKit/IDeviceKit.docc/ErrorReference.md) and [hardware observations](IDeviceKit/IDeviceKit.docc/HardwareEvidence.md) for troubleshooting.

## Run the tests

Select the **InstantSwitch** scheme and an iOS simulator, then choose **Product → Test**. The suite includes framework, app, and UI tests. Live pairing requires physical hardware.

## Use and warranty

You are free to use this code. It is provided as is, without warranty or guarantee of fitness for a particular purpose. You are responsible for any changes to your devices and their pairings.
