# Pairing an iDevices Instant Switch from a Mac

**Tested hardware** iDevices IDEV0008 Wall Switch, firmware 1.9.11, one occupied remote slot before the experiment. Local Wi-Fi, Apple Home and Bluetooth were available. The test used the owner's HomeKit authorization and a Swift implementation of the GoIP pairing request. No vendor cloud session or vendor private key was used by that client.

## What changed

The direct HomeKit trial sent the right kind of command to the wrong interface for this workflow. The wall switch rejected that trial with `0x8002`. In this experiment it accepted the same command structure on an authenticated GoIP connection. The two interfaces have different jobs in this implementation.

1. **Select the wired primary through HomeKit.** Read the supported toggle IIDs from `087CE305` and the current peers from `087CE304`. This product reported IID 10. Save the table in memory for comparison. The original experiment began with one vacancy.
2. **Authorize a local controller once.** Use the authenticated vendor service `CC3CE401` with suffix `-2C68-4C9A-9BA5-BACB2B243D0D`. Write each request to `CC3CE402` and read the corresponding response from `CC3CE403`. Coordinate exclusive access because a read consumes a response. The controller keeps its own signing key in the device-only Keychain.
3. **Verify over Wi-Fi.** Connect to the same product on TCP port 50008. Authenticate the switch against the public key obtained through HomeKit. Complete Pair Verify with the registered controller identity. Check the encrypted Get ID response against the selected primary. The short preliminary Wi-Fi ID check by itself cannot authenticate a switch.
4. **Associate the portable remote.** Scan the portable during the current blue flashing session. Send the request below on the verified connection. Keep the socket open for the result and reread the peer table independently.

### The owner-authorized exchange observed on the wall switch

| Request | Content | Response |
|---|---|---|
| Family 1, sequence 1, operation 1 | Get ID | 36 bytes, success, string identifier |
| Family 12, sequence 2, operation 19 | Get Credentials | 75 bytes, success, operation 20, map with key 2 for the ID and key 5 for the public key |
| Family 12, sequence 3, operation 11 | Add Pairing, 93 bytes | 19 bytes, status zero, operation 12 |

The owner interface accepted a four-entry MessagePack map. Key 2 held the controller's 36-byte lowercase UUID text as binary, key 3 was integer 4 (GoIP), key 5 held its 32-byte Ed25519 public key as binary, and key 6 was integer 1 (admin). This registers a persistent controller with real authority on the selected switch. Protect the local identity. Do not register a new controller each time a remote is added.

The successful Mac request used the map structure observed during an earlier owner-authorized iOS startup. The test did not establish the original iOS app's scalar choices or whether lower privileges suffice.

The Mac completed family 12 operations 7 and 9 and received responses 8 and 10. A fresh connection subsequently succeeded without repeating Add Pairing. The implementation used CryptoKit, verified the accessory signature, and successfully decrypted a subsequent control reply. It reused the service information read through HomeKit.

### The Instant Switch command

The BLE service-data value for `FF1D` supplies the first six bytes, in order. Convert each to two uppercase hex digits and join with colons. Do not include the AD header or UUID. Avoid caching values across pairing sessions. No GATT connection to the remote is needed to construct this request.

The application frame consists of the MessagePack uint32 marker `0x47495031`, uint32 total frame length, family 1, sequence, Boolean false, operation 24 and the following map. There is no outer array.

| Key | Value |
|---|---|
| 2 | Binary, 17 bytes of colon-separated ASCII remote ID |
| 1 | Integer toggle service IID, 10 on this unit |
| 8 | Signed byte −127, encoded as `d0 81` |

In the Mac trial, Verify used sequences 1 and 2, encrypted Get ID used 3 and command 24 used 4. With these values the command is 40 bytes before protection. No commands 25 or 26 preceded it. The immediate response was an 18-byte family 2 message with status zero.

### Distinguishing acceptance from association

Register the result listener before sending command 24. The first result notification carries a binary address and a numeric status. An empty or different address can still accompany a useful failure code. Check the peer table independently before reporting success.

## Live result on 30 December 2026

**The independent Mac client paired the remote.** The owner confirmed both ends of the rocker operated the intended light. No explicit remove operation or factory reset was sent.

| Observation | Evidence |
|---|---|
| Initial state | One of two slots occupied. New advertised ID absent. |
| First attempt | Request accepted. A 25-byte type 9, subtype 6 notification had a different address. The original strict matcher timed out. Three reads still showed the previous ID. The owner reported restarting discovery around this attempt. The cause of the failure is undetermined. |
| Fresh scan and second attempt | Request accepted. A 23-byte type 9, subtype 6 notification carried a six-byte address different from the requested ID and result zero. |
| Confirmation | Three separate HomeKit reads showed the fresh advertised ID in slot 1, IID 10. The previous ID was gone. Slot 2 remained empty. Both ends of the rocker worked. |

The original client displayed a timeout even after the successful device event because it waited for the result address to match. In this first trial the requested ID appeared directly in the table. The over-the-air exchange between the primary and the remote was not captured.

### iPhone XS attempt with one free slot

An IDEV0008 acknowledged sequence 4, command 24 for IID 10 after 128 ms. A 25-byte family 9, subtype 6 result arrived after 5.037 seconds with code `0x8011`. Five HomeKit reads found the original entry unchanged and the selected ID absent. No remove operation was sent. This establishes a failed association with capacity available. The generic result does not identify which step failed.

The live scanner now checks for fresh FF1D data immediately before submission and stops scanning on the phone before sending command 24. With that change the switch acknowledged the next attempt after 15 ms, returned the same `0x8011` after 5.014 seconds, and left the table unchanged on all five reads. Stopping the phone scan alone did not resolve this failure.

Debug builds offer **Check Signal from Wall Switch** separately from pairing. Command 25 takes the selected pairing ID as a binary field. The switch returns scan results in family 9, subtype 5. Key 2 holds the pairing ID, key 7 the Bluetooth address, and key 8 the signal strength. The check selects by key 2, then sends command 26 to stop the scan. A match demonstrates reception during the check. A quiet or unsupported check is inconclusive.

One check was inconclusive. The following check reported **−66 dBm** for the selected pairing ID on the wired switch. This confirms agreement on the advertised ID at that moment. It does not prove a connection or successful association.

### Repeat with the Mac prototype on the same destination

The original prototype screen was specific to the first wall switch. A temporary Catalyst screen used the original compiled GoIPStudy module and the RelayScope Bluetooth scanner. The Mac matched the second switch's HomeKit and Wi-Fi IDs. Verification returned `0x8012` until the owner authorized registration of the existing Mac controller on this switch. Verification and encrypted Get ID then succeeded.

The prototype sent command 24 once at +0.21 s. The 18-byte acknowledgment arrived at +0.22 s and the 25-byte result at +5.24 s. The result was 32785 (`0x8011`) with a different token. This reproduces the failure with the original command implementation. A separate offline check also produced identical 40-byte requests from the two Swift encoders for 256 synthetic IDs at sequence 4 and IID 10. The actual encrypted traffic was not compared.

HomeKit reads at samples 1, 3, 6 and 10 showed the original table unchanged. The final read after the prototype returned still showed one of two slots occupied and the requested ID absent. There was no removal or second submission.

### Recovery with one saved remote and one vacancy

The second primary repeatedly returned 6 (`MasterReverifying`) in `087CE302`. Its saved remote showed 1 (`NotReachable`) in key 1 of `087CE303` and failed the owner's rocker test. A normal authenticated family 1 command 7 returned zero. The original table remained unchanged. About 17 seconds later the primary returned 3 (`MasterSwitch`) and the saved remote returned 6 (`Verified`). The two characteristics use different enums.

On a fresh verified connection the Mac requested a directed scan (25). The wall switch reported the selected pairing ID at −77 dBm. After the stop (26) succeeded, the Mac sent one command 24 at +5.30 s. The acknowledgement arrived at +5.31 s. At +32.82 s the result was zero and its token matched the scan's key 7 radio address. The table had two occupied rows. No removal or factory reset was sent. The owner confirmed both remotes operated the light independently.

The new advertisement ID was absent from that final table read. A subsequent read found two verified status entries and two saved entries, with only the first saved ID common to both lists. The framework therefore also accepts a radio-correlated success with the original peer retained, two verified remotes in master state and a stable second saved entry. A count increase by itself is insufficient.

This trial changed primary state and used a fresh directed scan before pairing. It does not isolate which change resolved the generic failure. The physical test ran on the Mac prototype.

### Managing two slots

Command 24 has no slot parameter. The incoming control table is an array of maps in which key 1 holds the identifier and key 2 holds the service IID. The command reverses those roles. Updating an existing identifier's IID preserves the entries. The firmware chooses the slot for a new association.

Before removing a remote, verify that its pairing ID still appears in the status list. The request contains family 12, sequence, false, operation 21, then the pairing ID as a single binary field. The response operation is 22. For a one-byte sequence and 17-byte ID, the unprotected request is 33 bytes. Controller removal is a separate operation outside this implementation.

The removal request uses the pairing ID from `087CE303` key 9. The toggle mapping in `087CE304` key 1 is read separately. The two lists can differ. In the two-slot case the app requires two distinct IDs per list with at least one exact match. Matching the remaining pair by elimination is an inference. It displays both suffixes when they differ and rechecks the selected status, IDs, master state and full table before sending.

After an earlier XS replacement attempt, both entries remained saved. Both remotes were unreachable, the primary reported state 1, and only the first ID matched across lists. After a normal restart the same table remained, both IDs matched, and state returned to 3. The original rocker worked again while the second entry remained unreachable. These observations do not establish which ID the switch accepted or why removal failed.

After the revised app was installed on the XS, the owner reported successful pairing and verified both ends of the rocker. The final exchange was not captured, so the report confirms the outcome without establishing which protocol step resolved the earlier failure.

## Reproduction

The live experiment ran an independent signed Swift Mac Catalyst client. No app binaries, household names, IP addresses, private keys or actual peer IDs are included.
