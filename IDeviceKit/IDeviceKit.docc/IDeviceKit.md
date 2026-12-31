# ``IDeviceKit``

Pair a battery-powered iDevices Instant Switch with a wired switch already in Apple Home.

## Overview

The tested primary is the iDevices IDEV0008 Wall Switch running 1.9.11. The host selects an authorized HomeKit accessory. This framework manages local discovery, controller authentication, Bluetooth advertisements, the two peer entries and readback. It contains no views and makes no cloud requests.

The owner confirmed that both ends of the rocker worked after pairing from the iPhone XS. Review <doc:HardwareEvidence> before testing on a switch with existing remotes.

### Use the observable pairing workflow

The InstantSwitch app is a reference implementation. It presents the state provided by this framework. To build your own interface, retain a ``HomeInventory`` on the main actor and call `requestAccess()`. Display `devices` for browsing or `pairingCandidates` for selection.

Create a ``PairingSession`` with that inventory. Call `await session.connect(to: device)` and observe `session.phase`. Ask for approval before calling `authorizeController()` in the permission phase. In the prepare phase, call `startScan()` when the user is ready. Pass the chosen entry from `session.devices` to `await session.select(remote)`.

In the review phase, wait for `session.confirmation`. Present the requested confirmation and submit `await session.pair(remote)` or `await session.pair(remote, replacing: choice)` only after approval. The receipt becomes available on completion. On failure, present `session.message` and the available recovery actions. Call `session.stopScanning()` on dismissal or backgrounding.

The following sections describe the lower-level APIs for hosts that manage their own HomeKit inventory and workflow.

### Configure the host

1. Embed and sign IDeviceKit in an iOS 18 or Mac Catalyst 18 app. Enable HomeKit on the app identifier and target. For a sandboxed Mac app, enable outgoing network connections and Bluetooth.
2. Include `NSHomeKitUsageDescription`, `NSLocalNetworkUsageDescription`, `NSBluetoothAlwaysUsageDescription` and `NSBonjourServices` with `_hap._tcp`. The sample configuration contains the keys.
3. Create and retain an `HMHomeManager` and wait for its homes callback and authorization. Use each accessory’s unique identifier for selection. Names can repeat across homes and rooms.
4. Use a physical device for pairing. Local Wi-Fi must reach the wall switch on TCP 50008. Remote Home hub access alone is insufficient. The simulator can exercise the UI and tests.

### Check access first

```swift
import HomeKit
import IDeviceKit

@MainActor
func connect(_ accessory: HMAccessory) async throws -> HomeKitPrimary {
    let primary = try HomeKitPrimary(accessory: accessory)
    try await InstantSwitchManager.shared.verifyController(on: primary)
    return primary
}
```

Keep the primary for the session. Bonjour resolves the HAP identifier read via HomeKit. Where multicast is unavailable, pass the known private IPv4 address to ``HomeKitPrimary/init(accessory:address:)``. The endpoint must still authenticate. The sample retains the primary across an authorization prompt.

### Ask the owner before enrollment

Only offer registration for ``PairingFailure/authorizationRequired``. Explain that enrolling this app grants **persistent administrator access** to this switch. After explicit approval, call `try await InstantSwitchManager.shared.registerController(on: primary)`. Registration also verifies the session. Canceling later does not remove that authority. This framework has no controller-revocation API.

One app-local signing identity is kept in the non-synchronizing, unlocked-device-only Keychain. It is independent of any earlier test client. The public key is enrolled separately for each wall switch. Never create a replacement identity on a transient Keychain error. A lost key, erased preferences or a different signing group may require owner recovery.

### Scan, select and confirm

Keep an ``InstantSwitchScanner`` alive, call `start()` while the remote flashes blue, and observe `devices` and `state`. Select the intended remote and the destination wall switch. The app does not contact a former wall switch. Disclose that a full destination can replace a remote. At confirmation, keep scanning through controller verification.

```swift
@MainActor
func associate(_ remote: NearbySwitch, scanner: InstantSwitchScanner,
               primary: HomeKitPrimary,
               confirm: ([ReplacementChoice]) async -> ReplacementChoice?) async throws -> PairingReceipt? {
    let manager = InstantSwitchManager.shared
    let options = try await manager.replacementChoices(on: primary, remote: remote, scanner: scanner)
    var choice: ReplacementChoice?
    if !options.isEmpty {
        guard let selected = await confirm(options) else { return nil }
        choice = selected
    }
    return try await manager.pair(on: primary, remote: remote, scanner: scanner, replacing: choice)
}
```

Stop scanning on dismissal or backgrounding. A scan expires in 60 seconds and a listed observation in 10. The live overload checks for a new FF1D report after confirmation, less than three seconds old at the final check. If the same peripheral advertises conflicting IDs, start a new scan. Restarting pairing mode may change the ID. A device name or Core Bluetooth UUID cannot substitute for the FF1D bytes. Never submit from repeated discovery callbacks.

When the primary is stuck reverifying an unreachable saved remote, try waking the saved remote. If the condition persists, offer `restartForReverification()` only after the user approves a brief interruption. It checks for one saved peer, sends a normal restart once and waits for that peer to verify again. Begin a fresh scan after recovery.

With one occupied row the primary scans for the selected pairing ID before pairing. The client waits for scan stop confirmation and rechecks the saved table on the same primary. It submits one association request on the verified connection. If the discovery ID differs from the saved ID, the client requires a success event matching the selected radio, both remotes verified, the original peer retained and one stable new row.

### Interpret the receipt

The manager reads the two rows over HomeKit. It returns the one-based **actual** position. The firmware chooses placement. Even a free row does not guarantee every existing entry will survive. Check ``PairingReceipt/previousEntryChangedByDevice`` and test both ends of the rocker.

| Before the request | Behavior |
| --- | --- |
| The advertised ID is present | Return without writing. |
| At least one row is empty | Send a single association request. |
| Both rows are occupied by other IDs | Offer both rows. Remove only the confirmed choice, verify the other ID and vacancy, then associate. |
| No choice supplied for a full table | Stop with ``PairingFailure/replacementRequired`` before removal. |
| The table changes unexpectedly | Stop before the next write. Inspect the current state. |

The current wall switch supplies both choices regardless of which controller paired them. A choice binds the saved table, status IDs, selected status, primary and incoming discovery ID. Present the slot and saved ID suffix together. When the status ID differs, display that suffix too. With exactly two peers, one exact ID match can identify the other by elimination. The removal command uses the status ID. Slot number does not establish age, and an ID suffix may differ from the printed name. Avoid logging identifiers, key material, raw replies or advertisements.

Call `try await primary.remoteSlotReport()` to inspect both lists without scanning, removing or pairing. This read-only report shows a status on a specific row only for an exact ID match. It identifies disagreements separately. Refreshing a report never retries a command.

Only one operation per primary can run in this process. Other controllers can still make changes. Registration, removal and addition are distinct writes. Cancellation and read failures do not undo them. After an ambiguous result, inspect the switch and test both ends of the rocker before attempting a new scan.

## Topics

### Present a pairing session

- ``HomeInventory``
- ``WallDevice``
- ``PairingSession``
- ``RemoteSlotReport``

### Choose a wall switch

- ``HomeKitPrimary``
- ``InstantSwitchManager``

### Find a portable switch

- ``InstantSwitchScanner``
- ``NearbySwitch``
- ``ReplacementChoice``

### Interpret the result

- ``PairingReceipt``
- ``PairingEvent``
- ``MasterPairing``
- ``PairingFailure``
- ``GoIPStatus``
- <doc:ErrorReference>
- <doc:HardwareEvidence>
