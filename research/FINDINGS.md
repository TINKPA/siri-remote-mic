# Siri Remote (3rd gen) microphone on macOS: technical notes

Device: Apple Siri Remote, 3rd generation (USB-C), vendor/product `0x004C:0x0315`, paired to a
Mac over Bluetooth LE. Tested on an Apple Silicon Mac running macOS 27.2.1 (build 26B131).

The tools referred to below are in this folder. Swift probes build with `swiftc -O x.swift -o x`;
none needs a permission grant except `gatt.swift` (Bluetooth). The lldb tools (`capture.sh`,
`capture_btle.py`, `find_hook.py`) need root and System Integrity Protection disabled.

## Summary

- The remote's audio arrives at the Mac as HID input report `0xFA`, one 99-byte payload every
  20 ms, each carrying one Opus packet (CELT, 20 ms, mono). It decodes cleanly with libopus.
- macOS never exposes it: `BTLEServer` receives it and hands it only to Apple's Siri pipeline
  ("DoAP"). It reaches neither IOHID nor CoreBluetooth, and no Core Audio device exists for it.
- With SIP disabled, a debugger breakpoint inside
  `-[HIDAppleSiriRemoteDevice handleAudioData:dataLength:]` sees every frame. That is what
  `remote-mic/tap.py` does.
- After a single press of the Siri key the remote keeps streaming for minutes.
- Feature report `0x99 = [1]` ("PushToTalk") makes the Siri key report the real press duration.

## What the Mac exposes

`BTLEServer` (`/usr/sbin/BTLEServer`, class `HIDAppleSiriRemoteDevice`) owns the remote's
HID-over-GATT service and republishes it as seven `IOHIDUserDevice`s. Except for the buttons
interface they are "keyhole" tunnels: one vendor report `0xFF`, 208-byte Input + Feature.

| interface (usage page:usage) | report map | kernel driver (AppleBluetoothRemote.kext) |
|---|---|---|
| 0C:01 | real: input `0xFB`, 3 bytes (Siri = `0x20` in byte 1) | AppleEmbeddedBluetoothButtons |
| 0C:04 | tunnel `0xFF` | AppleEmbeddedBluetoothAudio: a stub; `start()` only sets BootProtocol, no audio code |
| 0C:0109, FF00:0B, 0D:01, 20:42, 20:E0 | tunnel `0xFF` | Proximity / DeviceManagement / Touch / Sensors |

`GetReport(feature, 0xFF)` returns 1 byte; BTLEServer logs it as `keyholeID 0xf0/0xf1`
(`getfeat.swift`).

## Experiments without SIP changes

1. **Raw input reports** (`rawlisten.swift`) on all seven interfaces, Siri key held 5 to 7 s
   while speaking: only `0xFB` button reports. No audio reaches IOHID.
2. **PushToTalk** (`ptt.swift`): `IORegistryEntrySetCFProperties` on
   `AppleEmbeddedBluetoothDeviceManagement` with `{"PushToTalk": true}`. From the driver's
   disassembly, for product IDs `0x314`–`0x316` this sends `setFeatureReport(0x99, [1])`.
   Accepted (`0x0`). Before it, the Siri key reports ~0.2 s pulses even when held; after it,
   key-down and key-up follow the real hold. The setting does not appear to survive a
   reconnect, so the agent re-applies it on connect, after each key-up and every 30 s.
3. **Feature `0xF0 = 0xAF`** ("input enable" in the Linux driver) via the FF00:0B tunnel
   (`setfeat.swift`): accepted, no visible change.
4. **bluetoothd logging** (`log stream`, "Dispatching indication for device ..."): after the
   Siri key is pressed the remote sends GATT notifications at exactly 50 per second (one per
   20 ms) to BTLEServer's central session, and none before. That matches the Opus frame
   cadence documented for this remote family.
5. **CoreBluetooth** (`gatt.swift`): the remote shows only Device Information, Battery and the
   vendor service `F5873412-D314-B885-A5AA-EFA546123981` (one read/write characteristic). The
   HID service is hidden from apps.

## Where the audio goes

BTLEServer contains a Siri audio pipeline named DoAP (`DoAPSiriRemoteDevice`, `DoAPAudioRelay`,
`DoAPAudioRelayHub`, XPC service `com.apple.bluetooth.doap`). Audio is relayed only to Siri's
voice controller, through an XPC client that must satisfy a code-signing requirement, and is
otherwise dropped (log: "DoAPSiri - Audio data ignored"). Nothing republishes it as HID or as a
Core Audio device.

## Routes to the bytes

| route | needs | verdict |
|---|---|---|
| IOHID | nothing | closed: BTLEServer consumes report `0xFA` |
| CoreBluetooth, direct GATT | Bluetooth permission | closed: the HID service is hidden |
| DoAP relay XPC client | an Apple-signed client | closed unless SIP is disabled |
| HCI sniffing (PacketLogger), as done for the 1st-gen remote | Apple's "Additional Tools for Xcode" and a root helper | probably open; not tried here |
| debugger hook in BTLEServer | SIP disabled, root | **works**; used by this project |

## Capturing the frames (SIP disabled)

`capture.sh` / `capture_btle.py` attach lldb to BTLEServer and set breakpoints on
`-[HIDAppleSiriRemoteDevice handleAudioData:dataLength:]` (the same selector also exists on
`DoAPSiriRemoteDevice` and `DoAPDevice`; `handleInputReport:reportLength:timestamp:` did not
resolve). The binary is stripped, so the method implementations are found at run time through
the Objective-C runtime (`class_getInstanceMethod` + `method_getImplementation`).

At the method entry `x2` points to the payload and `x3` holds its length. One 5-second press gave
229 calls, every `dataLength` 99, sequence numbers 0 to 228 with no gaps, and byte 5 always
`0xB8`. `decode_capture.py` decoded them with libopus at 16 kHz to 4.58 s of clean audio with no
rejected packet.

## Payload format (report `0xFA`, 99 bytes, report ID not included)

| bytes | meaning |
|---|---|
| 0–1 | unknown (mostly `00 00`) |
| 2–3 | sequence number, u16 little-endian, +1 per frame |
| 4 | N = length of the Opus packet (seen ~65–95) |
| 5 … 5+N−1 | one Opus packet |
| rest | padding, ignore |

The Opus TOC byte is always `0xB8`: configuration 23 (CELT-only, wideband, 20 ms), mono, one
frame per packet. It is plain Opus without extra framing, so `payload[5:5+N]` goes straight to
`opus_decode`. libopus decodes it at 16 kHz (320 samples per frame) or 48 kHz (960). Gaps in the
sequence number can be filled with Opus packet-loss concealment (`opus_decode` with no data).

```python
seq = int.from_bytes(p[2:4], "little"); n = p[4]
k = opus_decode(dec, p[5:5 + n], n, pcm, 320, 0)   # dec = opus_decoder_create(16000, 1, &err)
```

## Streaming behaviour

After a single short press of the Siri key the remote keeps sending frames at 50 per second
for minutes, across further presses. The stream is therefore not tied to the key being held.
A practical consequence: an app that wants press-to-start / press-to-stop must track the key
itself rather than wait for the stream to end. The agent toggles a session per tap, treats a
press longer than 0.6 s as push-to-talk, and ends a session after 3 s without frames.

## The hook used by `remote-mic/tap.py`

- `capture_btle.py` breaks at the method entry. The tap instead breaks on the instruction
  `mov x20, x3` at IMP + 0x14 (after the `pacibsp` prologue), where `x2` and `x3` still hold
  the data pointer and the length. Before setting the breakpoint the tap checks both
  instruction words (`pacibsp` = `0xd503237f` at IMP, `0xaa0303f4` at IMP + 0x14) and refuses to
  hook if either differs.
- The offset from the image base differs per BTLEServer build, so `tap.py` keeps a table keyed by
  the image UUID of the loaded slice. `find_hook.py` prints the values for a new build.
  BTLEServer is a universal binary with `x86_64`, `arm64e` and `arm64e.x1` slices with
  different UUIDs; which arm64 slice a Mac loads may depend on the CPU, so two Apple Silicon Macs
  on the same macOS version may need different entries.
- A lighter hook is not available to a third-party process: a home-grown Mach exception handler
  does not work, because the kernel kills a non-Apple process that calls `thread_set_state` on
  BTLEServer's threads (`EXC_GUARD`, `THREAD_SET_STATE`). lldb's `debugserver` is Apple-signed
  and allowed.
- Cost: on every frame BTLEServer stops, lldb reads at most a few hundred bytes, and the process
  continues. This happens 50 times a second while the remote streams and not at all otherwise.

## Open questions

- Whether a partial SIP configuration (for example only debugging restrictions lifted) is
  enough. Only fully disabled SIP was tested.
- Whether the HCI-sniffing route works on the 3rd-gen remote without SIP changes.
- The meaning of payload bytes 0–1.
