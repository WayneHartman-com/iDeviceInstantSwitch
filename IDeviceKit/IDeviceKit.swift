import Foundation

/// A failure at a boundary where the host may need to change its next action.
///
/// A failed read after a write can leave the hardware changed. Inspect the switch
/// before starting a new attempt. See <doc:ErrorReference> for recovery steps.
public enum PairingFailure: LocalizedError, Equatable, Sendable {
    /// Another operation owns the accessory, or an unread response occupied the mailbox.
    case busy
    /// The two peer rows cannot be interpreted safely.
    case invalidTable
    /// The selected advertisement expired or has an invalid FF1D value.
    case invalidRemote
    /// The primary did not report the chosen ID during its directed scan.
    case signalMissing
    /// The primary is still trying to verify the saved remote.
    case reverifying
    /// A restart request was sent, but readiness could not be confirmed.
    case restartUnconfirmed
    /// Both slots are occupied. Present the current choices before replacing one.
    case replacementRequired
    /// The live status IDs cannot be matched safely to the saved toggle mappings.
    case inconsistentRemotes
    /// The switch is not in master state with its stored peers.
    case primaryNotReady
    /// A peer changed between two snapshots.
    case staleTable
    /// The exact expected survivor could not be verified after removal.
    case removalUnconfirmed
    /// The exchange that returned a nonzero status. This describes the source
    /// of the code, without assuming a particular cause for a generic error.
    public enum Operation: String, Sendable, Equatable {
        /// HomeKit identification or public information request.
        case identification = "HomeKit identification"
        /// Unauthenticated local network endpoint check.
        case discovery = "Wi-Fi discovery"
        /// HomeKit Add Pairing for this app's local controller.
        case registration = "Controller registration"
        /// Authenticated connection setup before a remote command.
        case verification = "Controller verification"
        case restart = "Wall switch restart"
        /// Remove Secondary, operation 21, for a full table.
        case removal = "Remote removal"
        /// The immediate family 2 reply to command 24.
        case request = "Pairing request"
        /// Family 9 subtype 6 notification, observed before unsuccessful readback.
        case result = "Pairing result"
    }

    /// Vendor reply with its originating exchange. Preserve both when reporting a failure.
    case deviceStatus(Operation, UInt64)

    /// A status from a transport without exchange context.
    case rejected(UInt64)
    /// A frame, value, sequence or data type failed validation.
    case invalidResponse
    /// This product does not expose the verified IDEV0008 firmware and services.
    case unsupportedPrimary
    /// No usable local IPv4 address was resolved for this accessory.
    case addressUnavailable
    /// The authenticated accessory and the local network endpoint disagree.
    case identityMismatch
    /// The association could not be confirmed during the readback window.
    case noConfirmation
    /// A removal was confirmed, but the incoming pairing was not confirmed.
    case replacementIncomplete
    /// An earlier registration succeeded for this app and primary.
    case registrationAlreadyAttempted
    /// The local controller has no usable authorization on this primary.
    case authorizationRequired
    /// HomeKit or the local connection cannot reach the selected device.
    case unreachable
    /// The connection deadline elapsed without a complete response.
    case timedOut
    /// The local controller record could not be used. The optional value is a Keychain OSStatus.
    case keychain(Int32?)

    /// A user-facing description with a next step where recovery is possible.
    public var errorDescription: String? {
        switch self {
        case .busy: "The switch is busy. Close other pairing sessions and try again."
        case .invalidTable: "The wall switch returned an unfamiliar list of remotes. Check its firmware."
        case .invalidRemote: "The Bluetooth signal expired or changed. If the remote is flashing blue, scan again without resetting it."
        case .signalMissing: "The wall switch didn’t see this remote. Keep it flashing blue nearby and scan again. No pairing request was sent."
        case .reverifying: "The wall switch is still trying to reconnect to its saved remote. The second slot is free."
        case .restartUnconfirmed: "The wall switch hasn’t confirmed it’s ready. Check its status in Home before continuing."
        case .replacementRequired: "Both slots are full. Choose which saved remote to replace."
        case .staleTable: "The saved remotes changed during setup. Check which ones still work before continuing."
        case .inconsistentRemotes: "The wall switch’s status and saved remotes don’t agree. No removal was sent. Check the remotes again."
        case .primaryNotReady: "The wall switch isn’t ready to replace a remote. No removal was sent. Check the saved remotes again when the switch reconnects."
        case .removalUnconfirmed: "The switch acknowledged removal, but its records didn’t confirm a free slot with the other remote still saved. No new pairing request was sent."
        case .rejected(let code): Self.message(for: code)
        case .deviceStatus(let operation, let code):
            Self.message(for: code, operation: operation)
        case .invalidResponse: "The switch sent an unexpected response. Check the device and firmware."
        case .unsupportedPrimary: "Pairing requires an iDevices IDEV0008 wall switch running firmware 1.9.11."
        case .addressUnavailable: "Check Local Network access and Wi-Fi, or enter the wall switch’s private IPv4 address."
        case .identityMismatch: "The wall switch could not be authenticated. Check the selected device and its address."
        case .noConfirmation: "The wall switch hasn’t confirmed this remote. Test both ends of the rocker before trying again."
        case .replacementIncomplete: "The previous remote was removed. The new one could not be confirmed. Test it before retrying."
        case .registrationAlreadyAttempted: "This app already registered with this switch. Reconnect to verify its access."
        case .authorizationRequired: "Authorize this app on the selected wall switch before pairing."
        case .unreachable: "Check that the switch responds in Home and that your Wi-Fi can reach it on TCP port 50008."
        case .timedOut: "The switch took too long to respond. Check its current state before trying again."
        case .keychain(let status): "Couldn’t use the controller key. Unlock this device and retry." + (status.map { " (OSStatus \($0))" } ?? "")
        }
    }

    /// A fresh scan may help only for selected remote-association errors.
    /// This never authorizes replay, enrollment or automatic removal.
    public var suggestsRescan: Bool {
        if self == .invalidRemote || self == .signalMissing || self == .reverifying { return true }
        guard case .deviceStatus(let operation, let code) = self,
              operation == .request || operation == .result else { return false }
        return [0x8011, 0x8015, 0x8018, 0x8806].contains(code)
    }

    private static func message(for code: UInt64, operation: Operation? = nil) -> String {
        let status = UInt32(exactly: code).map { GoIPStatus($0).description } ?? String(code)
        let advice: String = switch code {
        case 0x8002, 0x8012: "Check this app’s authorization on the wall switch."
        case 0x8003, 0x8016, 0x8017: "Wait for the current pairing session to finish."
        case 0x8013: "The switch has no available peer capacity."
        case 0x8014: "The attempt limit was reached. Wait before trying again."
        case 0x8011 where operation == .result:
            "The wall switch couldn’t complete pairing. Its list of saved remotes stayed unchanged. No existing remote was removed."
        case 0x8011, 0x8015, 0x8018, 0x8806:
            switch operation {
            case .request, .result:
                "The wall switch didn’t confirm this remote. If it’s still flashing blue, scan again without resetting it."
            case .registration, .verification:
                "Check this app’s controller access before trying again. Leave the remote as it is."
            case .removal:
                "Check the existing remotes before retrying. No new pairing request was sent."
            default:
                "Check the wall switch connection before trying again."
            }
        case 0x801f, 0x8803: "The switch timed out. Check both ends of the rocker before retrying."
        default: "The switch rejected the request."
        }
        let source = operation.map { $0.rawValue + " · " } ?? ""
        return "\(advice)\n\n\(source)\(status)"
    }
}

extension PairingFailure {
    /// Translate private transport types only at the public API boundary.
    /// Preserve system errors so callers can inspect the original HomeKit domain and code.
    static func translate(_ error: Error) -> Error {
        switch error {
        case ControllerIdentity.Failure.missing: return Self.authorizationRequired
        case ControllerIdentity.Failure.unavailable(let code): return Self.keychain(code)
        case is ControllerIdentity.Failure: return Self.keychain(nil)
        case VerifyError.denied(let code): return Self.deviceStatus(.verification, code)
        case VerifyError.wrongPeer, VerifyError.badSignature: return Self.identityMismatch
        case is VerifyError, is PrimarySnapshot.Block: return Self.invalidResponse
        default: return error
        }
    }
}
