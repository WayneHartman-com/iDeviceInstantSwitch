import IDeviceKit
import SwiftUI

/// One explicit user action per operation. No scan callback can initiate a write.
struct PairingSheet: View {
    let home: HomeInventory
    let homeID: UUID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var session: PairingSession
    @State private var address = ""
    @State private var confirmRestart = false
    @State private var showingRemoteGuide = false

    init(home: HomeInventory, homeID: UUID) {
        self.homeID = homeID
        self.home = home
        _session = State(initialValue: PairingSession(inventory: home))
    }

    private var stepNumber: Int {
        switch session.phase {
        case .choose, .connecting, .address: 1
        case .permission, .authorizing: 2
        case .prepare, .restarting, .scan: 3
        default: 4
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if session.phase != .complete && session.phase != .failed {
                    ProgressView(value: Double(stepNumber), total: 4) {
                        Text("Step \(stepNumber) of 4")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: Double(stepNumber)))
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 12)
                    .tint(.teal)
                    .transition(.opacity)
                }
                ZStack {
                    List { stepContent }
                        .scrollContentBackground(.hidden)
                        .id(session.phase)
                        .transition(stepTransition)
                }
                .clipped()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .animation(reduceMotion ? nil : .smooth(duration: 0.27), value: session.phase)
            #if DEBUG
            .disabled(session.checkingSignal)
            #endif
            .navigationTitle("Add Instant Switch")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !session.phase.working && session.phase != .complete { Button("Cancel") { dismiss() } }
                }
            }
            .interactiveDismissDisabled(session.phase.working)
            .sheet(isPresented: $showingRemoteGuide) { InstantSwitchGuide() }
            .alert("Restart \(targetName)?", isPresented: $confirmRestart) {
                Button("Cancel", role: .cancel) {}
                Button("Restart") { Task { await session.restartPrimary() } }
            } message: {
                Text("The light and its controls may be briefly unavailable. The wall switch keeps its pairings. You can scan again once the saved remote reconnects.")
            }
            .onDisappear { session.stopScanning() }
            .onChange(of: phase) { _, newPhase in
                if newPhase == .background { session.stopScanning() }
            }
        }
        .presentationDetents([.large])
    }

    private var stepTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 14)),
            removal: .opacity.combined(with: .offset(y: -8))
        )
    }

    @ViewBuilder private var stepContent: some View {
        switch session.phase {
        case .choose: choose
        case .connecting: waiting("Checking the wall switch…", "Keep this device on the same local network.")
        case .address: network
        case .permission: permission
        case .authorizing: waiting("Authorizing this app…", "Keep the app open while the switch verifies your controller.")
        case .prepare: prepare
        case .restarting: waiting("Restarting \(targetName)…", "Keep the app open while the wall switch reconnects to its saved remote. This can take about a minute.")
        case .scan: scan
        case .review: review
        case .pairing: waiting("Pairing the remote…", "Keep both switches nearby. Confirmation can take up to a few minutes.")
        case .complete: complete
        case .failed:
            if session.canRescan {
                heading("antenna.radiowaves.left.and.right", "Pairing with \(targetName) stopped", session.message, color: .orange)
                if session.reverifying { existingRemoteStatus }
                if session.canReadSlots { SlotStatusSection(session: session) }
                action("Scan Again") { session.startScan() }
                Section { Button("Choose Another Wall Switch") { reset() } }
            } else {
                heading("exclamationmark.triangle", "Setup stopped", session.message, color: .orange)
                if session.canReadSlots { SlotStatusSection(session: session) }
                action("Start Again") { reset() }
            }
        @unknown default:
            Text("Pairing unavailable")
        }
    }

    @ViewBuilder private var choose: some View {
        let candidates = home.candidateRooms(in: homeID)
        if candidates.isEmpty {
            heading("lightswitch.off", "No compatible wall switches",
                    "Check that your \(HomeKitPrimary.supportedModel) is online in Apple Home and runs firmware \(HomeKitPrimary.supportedFirmware).")
            action("Check Again") { home.refresh() }
        } else {
            heading("lightswitch.on", "Choose a wall switch",
                    "Which wired switch should the Instant Switch control?")
            ForEach(candidates) { room in
                Section(room.title) {
                    ForEach(room.devices) { device in
                        Button { Task { await session.connect(to: device) } } label: {
                            HStack {
                                Text(device.displayName).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var network: some View {
        heading("wifi.exclamationmark", "Find \(targetName)", session.message)
        Section("Wall switch address") {
            TextField("Private IPv4 address", text: $address)
                .keyboardType(.decimalPad).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("Connect by Address") { if let target = session.target { Task { await session.connect(to: target, address: address) } } }
                .disabled(address.isEmpty)
            Button("Try Automatic Discovery") { if let target = session.target { Task { await session.connect(to: target) } } }
        }
        Section { SettingsLinkButton() }
    }

    @ViewBuilder private var permission: some View {
        heading("key", "Authorize this app", "Home access lets you see \(targetName). Pairing also requires a local controller on this wall switch.")
        Section {
            Text("Authorizing gives this app lasting administrator access to \(targetName), including control of the switch. The private key stays in this device’s Keychain.")
            Text("Canceling after authorization leaves that access in place.").foregroundStyle(.secondary)
        }
        action("Authorize on This Device") { Task { await session.authorizeController() } }
    }

    @ViewBuilder private var prepare: some View {
        VStack(spacing: 12) {
            Text("Look for a flashing blue light")
                .font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Bring the remote close to \(targetName). If it’s new, pull the battery tab on the back.")
                .foregroundStyle(.secondary)
            RemoteDiagram()
            Text("When the light flashes blue, scan without pressing any buttons.")
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .task { await session.checkReverification() }
        if session.reverifying { existingRemoteStatus }
        Section {
            Button {
                showingRemoteGuide = true
            } label: {
                Label("No blue light? View light guide", systemImage: "questionmark.circle")
            }
        }
        action("Scan for Instant Switches") { session.startScan() }
        if session.canReadSlots { SlotStatusSection(session: session) }
    }

    private var existingRemoteStatus: some View {
        Section("Existing remote unreachable") {
            Text("\(targetName) is trying to reconnect to a saved remote. Press the rocker on that remote to wake it, then check again. Leave the flashing remote in pairing mode.")
            Button("Check Again") {
                Task { await session.checkReverification() }
            }
            Button("Restart Wall Switch…") { confirmRestart = true }
        }
    }

    @ViewBuilder private var scan: some View {
        switch session.scanState {
        case .idle, .starting, .scanning:
            heading("antenna.radiowaves.left.and.right", "Choose your remote",
                    "Select the Instant Switch that’s flashing blue. If you see several, match the name on your device.")
            Section("Nearby") {
                ForEach(session.devices) { device in
                    Button(device.name) { Task { await session.select(device) } }
                }
                HStack { ProgressView(); Text("Scanning…").foregroundStyle(.secondary) }
            }
        case .denied:
            heading("lock", "Allow Bluetooth", "Enable Bluetooth access for Instant Switch in Settings.")
            Section { SettingsLinkButton() }
        case .poweredOff:
            heading("antenna.radiowaves.left.and.right.slash", "Bluetooth is off", "Turn Bluetooth on to find your remote.")
        case .unsupported:
            heading("iphone.slash", "Bluetooth unavailable", "Use a physical device with Bluetooth Low Energy.")
        case .expired:
            heading("clock", "Scan ended", "Make sure the portable switch is still flashing blue.")
        @unknown default:
            heading("questionmark.circle", "Bluetooth unavailable", "Return to the instructions and try again.")
        }
        Section { Button("Back to Instructions") { session.stopScanning() } }
    }

    @ViewBuilder private var review: some View {
        if let selected = session.liveSelection {
            heading("link", "Pair with \(targetName)?", "\(selected.name) will control this wall switch.")
            if let confirmation = session.confirmation {
                switch confirmation {
                case .pair:
                    Section { Text("Pairing can change an existing remote. Test both remotes afterward.") }
                    action("Pair Instant Switch") { Task { await session.pair(selected) } }
                case .replace(let choices):
                    Section {
                        ForEach(choices) { choice in
                            SavedRemoteRow(slot: choice.slot, suffix: choice.savedIDSuffix,
                                           pairingSuffix: choice.pairingIDSuffix,
                                           status: choice.status, wall: targetName, incoming: selected.name) {
                                Task { await session.pair(selected, replacing: choice) }
                            }
                        }
                    } header: {
                        Text("Both slots are full. Choose a remote to replace.")
                    } footer: {
                        Text("These are the wall switch’s saved IDs. They can differ from the names printed on the remotes. You’ll confirm before anything is removed.")
                    }
                @unknown default:
                    Text("Pairing unavailable")
                }
            } else {
                HStack { ProgressView(); Text("Checking saved remotes…") }
            }
            #if DEBUG
            Section {
                if session.checkingSignal {
                    HStack { ProgressView(); Text("Checking from \(targetName)…") }
                } else {
                    Button("Check Signal from Wall Switch") { Task { await session.checkSignal() } }
                }
                if !session.signalMessage.isEmpty { Text(session.signalMessage) }
            } footer: {
                Text("Optional. Checks whether the wall switch sees this remote without changing pairings.")
            }
            .disabled(session.confirmation == nil)
            #endif
        } else {
            heading("clock", "Signal lost", "Check for a flashing blue light and scan again.")
        }
        Section { Button("Scan Again") { session.startScan() } }
    }

    @ViewBuilder private var complete: some View {
        heading("checkmark.circle.fill", session.receipt?.wasAlreadyPaired == true ? "Already paired" : "Instant Switch paired",
                "Press the top of the rocker to turn on \(targetName), then the bottom to turn it off.", color: .green)
        if session.receipt?.existingPairingChanged == true {
            Section { Text("An existing pairing changed. Check your other remotes too.") }
        }
        action("Done") { dismiss() }
    }

    private var targetName: String { session.target?.displayName ?? "the wall switch" }

    private func heading(_ symbol: String, _ title: String, _ detail: String, color: Color = .teal) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 38, weight: .medium))
                .foregroundStyle(color).padding(18).background(color.opacity(0.12), in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
    }

    private func action(_ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { Text(title).font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
    }

    private func waiting(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).padding().frame(maxWidth: .infinity).listRowBackground(Color.clear)
    }

    private func reset() {
        address = ""
        session.reset()
        home.refresh()
    }
}

private struct SlotStatusSection: View {
    let session: PairingSession
    @State private var report: RemoteSlotReport?
    @State private var failure: String?
    @State private var refresh = 0

    var body: some View {
        Section("Saved remotes") {
            if let report {
                ForEach(report.rows) { row in
                    LabeledContent("Slot \(row.id)") {
                        if let suffix = row.savedIDSuffix {
                            VStack(alignment: .trailing) {
                                Text(suffix).monospacedDigit()
                                switch row.status {
                                case .verified: Text("Verified").foregroundStyle(.green)
                                case .unreachable: Text("Unreachable").foregroundStyle(.orange)
                                default: Text("Status unknown")
                                }
                            }
                        } else {
                            Text("Empty")
                        }
                    }
                }
                if !report.listsAgree {
                    Text("The switch reports \(report.liveCount) remote records and \(report.verifiedCount) verified. Some IDs differ from the saved slots.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if let failure {
                Text(failure).foregroundStyle(.secondary)
            } else {
                ProgressView("Checking saved remotes…")
            }
            Button("Refresh Remote Status") { refresh += 1 }
                .disabled(report == nil && failure == nil)
        }
        .task(id: refresh) {
            report = nil
            failure = nil
            do {
                let result = try await session.remoteSlotReport()
                if !Task.isCancelled { report = result }
            } catch {
                if !Task.isCancelled { failure = "Couldn’t read both remote lists. \(error.localizedDescription)" }
            }
        }
    }
}

private struct SavedRemoteRow: View {
    let slot: Int
    let suffix: String
    let pairingSuffix: String
    let status: ReplacementChoice.Status
    let wall: String
    let incoming: String
    let replace: () -> Void
    @State private var confirming = false

    var body: some View {
        Button { confirming = true } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Slot \(slot)").font(.headline).foregroundStyle(.primary)
                    Text("Saved ID ending in \(suffix)").font(.subheadline).foregroundStyle(.secondary)
                    if pairingSuffix != suffix {
                        Text("Status ID ending in \(pairingSuffix)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    switch status {
                    case .verified: Label("Verified", systemImage: "checkmark.circle").foregroundStyle(.green)
                    case .unreachable: Label("Unreachable", systemImage: "wifi.slash").foregroundStyle(.orange)
                    case .unknown: EmptyView()
                    @unknown default: EmptyView()
                    }
                }
                Spacer()
                Text("Replace…")
            }.contentShape(Rectangle())
        }
        .accessibilityIdentifier("replaceSlot\(slot)")
        .alert("Replace the remote in slot \(slot)?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Replace and Pair", role: .destructive, action: replace)
        } message: {
            Text("\(wall) will remove the remote with status ID ending in \(pairingSuffix) before pairing \(incoming). If pairing fails, the old remote will stay disconnected.")
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
struct SampleSavedRemotes: View {
    @State private var confirmed: Int?
    var body: some View {
        List {
            ForEach(1...2, id: \.self) { slot in
                SavedRemoteRow(slot: slot, suffix: slot == 1 ? "11:22:33" : "44:55:66",
                               pairingSuffix: slot == 1 ? "11:22:33" : "44:55:66",
                               status: slot == 1 ? .verified : .unreachable,
                               wall: "Table lights", incoming: "InstantSw-123456") {
                    confirmed = slot
                }
            }
            if let confirmed { Text("Confirmed slot \(confirmed)") }
        }
    }
}
#endif
