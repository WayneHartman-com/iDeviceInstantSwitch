# Error reference

Distinguish local validation errors, device replies and system failures before deciding how to recover.

## Local failures

``PairingFailure`` conforms to `LocalizedError`. Match the case in code and display its description to the user. Preserve the associated value for diagnostics. No automatic write retry is safe after an uncertain result.

| Case | Meaning and recovery |
| --- | --- |
| `busy` | A local operation or mailbox response is pending. Finish the other session. |
| `unsupportedPrimary` | Confirm IDEV0008, 1.9.11, one of each required vendor characteristic and toggle IID 10. |
| `addressUnavailable` | Check local-network permission, Bonjour forwarding and private IPv4. Supply the address manually when needed. |
| `unreachable`, `timedOut` | Verify Apple Home reachability, local routing and TCP 50008. Inspect state if a write may have left the app. |
| `authorizationRequired` | No local identity or an unregistered controller. Request explicit owner approval before registration. |
| `registrationAlreadyAttempted` | A prior enrollment or verification succeeded. Verify again without adding a second controller. |
| `keychain(status)` | Unlock this device. A system failure preserves its signed OSStatus. A missing status indicates unusable local identity data. Preserve existing keys. |
| `identityMismatch` | Wrong endpoint or signature. Stop and confirm the physical device. Never accept a new trust key from the socket. |
| `invalidTable` | Unexpected row count, duplicate ID, malformed ID or service tag. Stop before writing. |
| `invalidRemote` | Scan again. Use the current advertisement of the intended remote. |
| `reverifying` | The primary has a vacancy and is reconnecting to its unreachable saved peer. Wake that remote and recheck. If this persists, offer a normal restart with explicit confirmation. |
| `restartUnconfirmed` | The switch has not confirmed master state and the original verified peer. Check Home before taking another action. |
| `signalMissing` | A directed scan did not find the selected portable. Check for flashing blue and scan again. |
| `replacementRequired` | Read the two current choices, confirm one with the user, and pass that choice when pairing. No entry was removed. |
| `inconsistentRemotes` | The saved slots and live status records could not be correlated safely. Refresh remote status. No removal was sent. |
| `primaryNotReady` | The primary is outside master state. Check existing remote status. No removal was sent. |
| `staleTable` | Another operation changed the peers. Check their current state. |
| `removalUnconfirmed` | The removal was acknowledged, but both lists did not confirm the expected survivor and vacancy together. Refresh remote status. No new association was submitted. |
| `invalidResponse` | Unexpected frame length, type, sequence, service data or response. Check firmware compatibility. |
| `rejected(code)` | Inspect the numeric vendor status below. The operation that reported it matters. |
| `deviceStatus(operation, code)` | Use the displayed operation to distinguish controller verification, the pairing request and the remote result. |
| `noConfirmation` | HomeKit did not confirm the association. Test both ends of the rocker before trying again. |
| `replacementIncomplete` | A removal was confirmed, then the incoming ID remained absent. A vacancy may remain. |

Errors from HomeKit, cancellation and system cryptography can propagate intact. Preserve their domain and code. A transport failure after a removal can also leave a vacancy. Check actual state before doing anything else.

## GoIP reply codes

``GoIPStatus`` preserves numeric reply codes and their known protocol names. This table covers every mapped value. Unknown codes retain their number and display `UNRECOGNIZED_STATUS`. A type-2 response is an acknowledgement. A type-9 subtype-6 event is advisory. The peer table is authoritative.

| Hex | GoIP name | Interpretation or next check |
| --- | --- | --- |
| `0x0000` | `SUCCESS` | Request accepted. Verify the effect separately. |
| `0x8001` | `UNINITIALIZED` | Finish session initialization. |
| `0x8002` | `ACCESS_DENIED` | Check controller permission and the selected interface. |
| `0x8003` | `BUSY` | Allow the current operation to finish. |
| `0x8004` | `IO_ERROR` | Check transport and device availability. |
| `0x8005` | `OS_FAILED` | Device operating system failure. |
| `0x8006` | `OPERATION_FAILED` | Device reported a general operation failure. |
| `0x8007` | `BAD_ALLOC` | Device could not allocate memory. |
| `0x8008` | `BAD_MESSAGE` | Check frame encoding and length. |
| `0x8009` | `UNKNOWN_MESSAGE` | Check the operation family. |
| `0x800A` | `BAD_VALUE_TYPE` | Check MessagePack types. |
| `0x800B` | `BAD_VALUE_NAME` | Check the requested field. |
| `0x800C` | `BAD_VALUE` | Check field contents. |
| `0x800D` | `VALUE_IS_READ_ONLY` | A write targeted a read-only value. |
| `0x800E` | `VALUE_IS_WRITE_ONLY` | A read targeted a write-only value. |
| `0x800F` | `BAD_PARAMETER` | Check arguments and ordering. |
| `0x8010` | `BAD_INSTANCE_ID` | Check the toggle service IID. |
| `0x8011` | `PAIRING_ERROR` | Generic error. Check primary state and the saved remote before retrying. See <doc:HardwareEvidence> for the observed recovery with one free slot. |
| `0x8012` | `PAIRING_AUTHENTICATION` | Check the registered controller and trust binding. |
| `0x8013` | `PAIRING_MAX_PEERS` | Check peer capacity for the operation that failed. |
| `0x8014` | `PAIRING_MAX_TRIES` | Stop attempts and allow the device to recover. |
| `0x8015` | `PAIRING_UNAVAILABLE` | Confirm pairing mode and readiness. |
| `0x8016` | `PAIRING_BUSY` | Let the pairing session finish. |
| `0x8017` | `PAIRING_IN_PROGRESS` | Wait for the pending result. |
| `0x8018` | `PAIRING_NOT_IN_PROXIMITY` | Bring the portable close to the primary. |
| `0x801E` | `UNKNOWN_COMMAND` | Verify firmware support for the command. |
| `0x801F` | `TIMEOUT` | Check readback for a late commit. |
| `0x8020` | `UNSUPPORTED` | This operation is unavailable on this device. |
| `0x8802` | `MISMATCHED_PAIRING_IDS` | Recheck identity and scan freshness. |
| `0x8803` | `TIMED_OUT` | Check readback before another attempt. |
| `0x8806` | `PAIRING_OUT_OF_RANGE` | Move the portable closer and rescan. |

An immediate command 24 rejection is a **Pairing request** error. A **Pairing result** comes from a type 9, subtype 6 notification. The first result triggers readback even when its token differs from the advertised ID. The 90-second deadline applies only while waiting for a result. Confirmation requires the selected ID in the table or the radio match and independent HomeKit checks described in <doc:HardwareEvidence>. There is no automatic command retry.
