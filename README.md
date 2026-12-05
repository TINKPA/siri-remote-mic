# siri-remote-mic

Use the microphone of an Apple Siri Remote (3rd generation, USB-C) as an audio input on a Mac.

macOS pairs the remote over Bluetooth LE and receives its microphone audio, but keeps that audio
for Siri: no app can record from it. This project copies the audio out of the Bluetooth daemon
with a debugger breakpoint, decodes it, and plays it into the [BlackHole](https://github.com/ExistentialAudio/BlackHole)
loopback device. Tapping the Siri key makes BlackHole the default input for the length of a
"session", so any app that records from the default input hears the remote.

**Example.** With Claude Desktop open and the optional key mapper installed, tap the Siri key: the
key mapper sends ⌘D, which starts Claude's voice input, and the agent switches the default input
to BlackHole. Speak into the remote from across the room. Tap the Siri key again: ⌘D stops voice
input, and 0.6 s later your previous input device is back. Holding the key for longer than 0.6 s
works as push-to-talk instead: the session ends when you let go.

> **This requires disabling System Integrity Protection and attaching a debugger to a system
> daemon as root.** Read [Risks](#risks) before installing. Unsupported by Apple; use at your
> own risk; not for managed or work Macs.

## Contents

- [Requirements](#requirements)
- [Install](#install)
- [Use](#use)
- [Microphone permission](#microphone-permission)
- [Health check and troubleshooting](#health-check-and-troubleshooting)
- [Uninstall](#uninstall)
- [How it works](#how-it-works)
- [How it was found](#how-it-was-found)
- [Risks](#risks)
- [Limitations](#limitations)
- [Status](#status)
- [Upstream](#upstream)
- [Credits](#credits)

## Requirements

| | |
|---|---|
| Mac | Apple Silicon. The hook is arm64e-specific; Intel Macs are not supported. |
| macOS | Tested on macOS 27.2.1 (build 26B131) only. Other versions need a new hook offset (see [After a macOS update](#after-a-macos-update)). |
| Remote | Apple Siri Remote, 3rd generation (USB-C), HID vendor/product `0x004C:0x0315`, paired to the Mac over Bluetooth. Older remotes are not supported by this code. |
| SIP | System Integrity Protection **disabled** (`csrutil disable` from recoveryOS). |
| BlackHole 2ch | `brew install blackhole-2ch` (device UID `BlackHole2ch_UID`). |
| libopus | `brew install opus` |
| Developer tools | Xcode or the Command Line Tools (`xcode-select --install`): `swiftc`, `lldb`, and the `python3` that can import lldb's Python module. Only tested with Xcode. |

### Pairing the remote to the Mac

1. Take the remote out of range of its Apple TV, or unplug the Apple TV.
2. Open System Settings → Bluetooth.
3. Hold **Back (‹) + Volume Up** for about 5 seconds.
4. Click **Connect** on the new, unnamed device row right away. BLE rotates the address, so
   older rows from earlier attempts are stale.

Over USB-C alone the remote only charges; the microphone and buttons need the Bluetooth pairing.
Pairing it to the Mac takes it away from the Apple TV.

## Install

```sh
git clone https://github.com/TINKPA/siri-remote-mic.git && cd siri-remote-mic
remote-mic/install.sh
```

`install.sh` runs as your normal user and asks for your password once (`sudo`) for the root part.
It:

1. checks Apple Silicon, SIP, libopus, BlackHole and lldb's Python module;
2. builds `remote-mic/agent.swift` (with an embedded `Info.plist` so macOS can name it in the
   Microphone prompt), signs it ad hoc and copies it to
   `~/Library/Application Support/siri-remote-mic/siri-remote-mic`;
3. installs a root-owned copy of `tap.py` to `/usr/local/libexec/siri-remote-mic-tap.py` and the
   LaunchDaemon `/Library/LaunchDaemons/local.siri-remote-mic.tap.plist`;
4. installs and starts the LaunchAgent `~/Library/LaunchAgents/local.siri-remote-mic.plist`,
   which runs the agent binary directly.

Then answer the Microphone prompt (next section).

Options (environment variables for `install.sh`):

| variable | default | |
|---|---|---|
| `BLACKHOLE_UID` | `BlackHole2ch_UID` | Core Audio UID of the loopback device to play into |
| `LIBOPUS` | `/opt/homebrew/lib/libopus.dylib`, else `/usr/local/lib/libopus.dylib` | libopus to load |
| `FORCE` | unset | `1` installs even if `csrutil status` does not say "disabled" |

### Optional: Siri key → ⌘D (`keys/`)

The agent only switches the input device; it does not start dictation. To make the Siri key also
press ⌘D (Claude Desktop's voice shortcut), install the small key mapper:

```sh
keys/install.sh
```

Then allow `siri-key` in System Settings → Privacy & Security → Accessibility. Edit `map` in
`keys/siri-key.swift` to send a different shortcut or to map more buttons, and run
`keys/install.sh` again. Any other key mapper that can see the remote's Siri key (HID usage page
`0x0C`, usage `0x04`) works too; Karabiner-Elements may be able to, but that is untested.

## Use

| action | effect |
|---|---|
| tap the Siri key | start a session: the default input becomes BlackHole 2ch, the remote starts streaming |
| tap it again | end the session; 0.6 s later the previous input returns |
| hold it for more than 0.6 s | push-to-talk: the session ends on release |
| no audio for 3 s | the session ends (remote out of range, or stopped streaming) |

The remote keeps streaming for minutes after a tap, independent of the key. A session is the
agent's idea of "you are talking now", not the remote's stream.

## Microphone permission

Any audio IO on BlackHole is a Microphone permission (TCC) check, because BlackHole has input
streams. So the agent, which only *writes* to BlackHole, still needs the Microphone permission.

- Under launchd the agent binary is its own "responsible process", so the permission belongs to
  `siri-remote-mic` itself. After `install.sh` starts it, macOS should ask whether
  "siri-remote-mic" may access the microphone. Click **Allow**.
- If you run the binary from Terminal for testing, macOS attributes it to Terminal, so the
  prompt and the grant are for Terminal, not for the LaunchAgent.
- The grant is tied to the binary's code signature. `install.sh` keeps the installed copy when
  the build has not changed; if it changes, macOS asks again.
- **A pending, unanswered permission prompt blocks Core Audio clients.** Symptom: right after
  installing, other apps' audio input or output hangs or stays silent, and recording apps freeze
  on start; the agent log may stop before its `output -> BlackHole 2ch` line. Fix: find the prompt (it may be behind
  other windows or on another Space) and answer it. If there is no prompt to answer, stop the
  agent with `launchctl bootout gui/$(id -u)/local.siri-remote-mic`, then reset and
  retry:

  ```sh
  tccutil reset Microphone local.siri-remote-mic
  launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.siri-remote-mic.plist
  ```

- If you clicked **Don't Allow**, enable `siri-remote-mic` in System Settings → Privacy & Security
  → Microphone, or reset as above.

## Health check and troubleshooting

```sh
remote-mic/check.sh
```

Read-only: SIP status, both launchd jobs, BTLEServer, the socket, and the end of both logs.

| log | |
|---|---|
| `~/Library/Logs/siri-remote-mic.log` | agent: sessions, input switching, PushToTalk |
| `/Library/Logs/siri-remote-mic-tap.log` | tap: hooking, frame counts, errors |

A healthy tap log shows `hooked BTLEServer pid ... build ...`, and `frames N` lines while the
remote streams. A healthy agent log shows `output -> BlackHole 2ch`, `listening on ...`,
`remote connected`, and `Siri down: start` / `restored input ...` for each session.

| symptom | likely cause |
|---|---|
| tap log: `unknown BTLEServer build` | macOS update, see below |
| tap log: `attach ... failed` | SIP is enabled, or another debugger is attached |
| tap log: `... is not a socket owned by uid ...` | something other than the agent created `/var/tmp/siri-remote-mic.sock`; remove it and restart the agent |
| agent log: `no audio device with UID ...` | BlackHole not installed or not loaded yet (restart coreaudiod or reboot) |
| agent log: `libopus not found` | `brew install opus`, or reinstall with `LIBOPUS=...` |
| input switches but apps hear silence | Microphone permission missing (see above), or the tap is not hooked |
| other apps' audio hangs after install | unanswered Microphone prompt (see above) |
| default input stuck on BlackHole | pick your microphone in System Settings → Sound; the agent also restores it on its next start |

### After a macOS update

The hook offset is specific to each build of `/usr/sbin/BTLEServer`. After an update that
changes it, the tap does not hook and logs `unknown BTLEServer build <UUID>` every 5 minutes;
nothing else happens. To add the new build:

```sh
sudo research/find_hook.py
```

It prints the build UUID, the method's first instructions and, if the instruction at `+0x00` is
`pacibsp` and the one at `+0x14` is `mov x20, x3` (`0xaa0303f4`), a line to add to `BUILDS` in
`remote-mic/tap.py`. Add it and run `remote-mic/install.sh` again. If the instructions differ,
Apple changed the method and the hook needs new research; do not guess an offset.

## Uninstall

```sh
remote-mic/uninstall.sh      # both jobs, the binary and the root-owned tap copy (asks for sudo)
keys/uninstall.sh            # if you installed the key mapper
```

Stopping the tap removes its breakpoint and detaches from BTLEServer. Stopping the agent restores
your input if it was BlackHole. Logs, the Microphone permission entry, BlackHole, opus and your SIP
setting are left as they are. To re-enable SIP, boot into recoveryOS and run `csrutil enable`.

## How it works

```
 Siri Remote (BLE)
   │  HID report 0xFA, 50 frames/s, one Opus packet each
   ▼
 /usr/sbin/BTLEServer ──► Apple's Siri relay (DoAP)          macOS keeps the audio here
   │  -[HIDAppleSiriRemoteDevice handleAudioData:dataLength:]
   │  breakpoint at IMP+0x14: x2 = frame pointer, x3 = length
   ▼
 tap.py  (LaunchDaemon, root, lldb/debugserver)
   │  reads the 99-byte frame, continues BTLEServer at once
   │  sendto() a unix datagram socket /var/tmp/siri-remote-mic.sock
   ▼
 siri-remote-mic agent  (LaunchAgent, your user)
   │  libopus decode at 48 kHz → ring buffer (40 ms jitter buffer, loss concealment)
   │  Core Audio output unit → BlackHole 2ch (stereo float)
   │
   │  IOHIDManager: Siri key (0C:04) → session start / stop
   │  default input  ⇄  BlackHole 2ch, previous input restored afterwards
   │  sets the remote's PushToTalk mode (feature 0x99 = [1])
   ▼
 any app recording from the default input (e.g. Claude Desktop voice)
```

Frame payload (99 bytes): `[0..1]` unknown, `[2..3]` sequence number u16 LE, `[4]` Opus length
N, `[5..5+N)` Opus packet (TOC `0xB8`: CELT, 20 ms, mono), rest padding.

Details worth knowing:

- **Why a debugger.** A third-party Mach exception handler would be lighter, but the kernel
  kills a non-Apple process that sets thread state on BTLEServer's threads. Apple's
  `debugserver` (used by lldb) is allowed once SIP is off.
- **Safety checks in the tap.** It only hooks a BTLEServer build listed in `BUILDS`, and only if
  the two instruction words it expects are at the hook address. It runs as a root-owned copy
  outside your checkout. It sends frames only if the socket path is a socket owned by the
  installing user's uid. On SIGTERM it removes the breakpoint and detaches.
- **PushToTalk.** By default the Siri key sends ~0.2 s pulses however long it is held. Setting
  `PushToTalk` on `AppleEmbeddedBluetoothDeviceManagement` (which sends feature report
  `0x99 = [1]` to the remote) makes key-down and key-up follow the real hold. The agent re-applies
  it on connect, after each key-up and every 30 s, because the remote sometimes drops back.
- **Input restore.** Once BlackHole has been chosen as an input, Core Audio falls back to it when
  the chosen input disappears (for example when AirPods disconnect). Outside a session the agent
  puts back the saved input, or the built-in microphone, whenever BlackHole becomes the default.

## How it was found

On current macOS the remote's audio never reaches IOHID or CoreBluetooth: BTLEServer keeps it
for Apple's Siri relay and drops it otherwise. Probing the HID interfaces, logging the Bluetooth
traffic, and finally breaking inside BTLEServer with lldb showed the frames and their layout;
they decode with stock libopus. The probes, the capture and decode scripts, and the full write-up
are in [`research/`](research/), starting with [`research/FINDINGS.md`](research/FINDINGS.md).

## Risks

This project works by turning off a core macOS security feature and by debugging a system daemon
as root. It is not supported by Apple and could break or misbehave at any macOS update. **Use it
at your own risk. Do not use it on a managed, work, school or shared Mac**: disabling SIP there
likely breaks policy and may be reported by device management.

**SIP must be disabled, system-wide.** System Integrity Protection limits what even root can do.
With it off, any process that gets root (malware, a compromised installer, a buggy script run
with `sudo`) can attach to and inject code into Apple's own system processes, which is exactly
what this project does to BTLEServer, and can tamper with system files and settings that SIP
normally protects. It makes a root compromise much harder to contain and easier to hide. The
setting applies to the whole Mac, at all times, not only while this project runs. Some macOS
features are unavailable with SIP disabled on Apple Silicon (for example, running iPhone and iPad
apps). If you stop using this project, uninstall it and re-enable SIP (`csrutil enable` from
recoveryOS).

**A root process debugs a system Bluetooth daemon.** The tap runs as root and attaches lldb to
`/usr/sbin/BTLEServer`, the daemon that serves Bluetooth LE input devices: the remote, and also
BLE keyboards, mice, trackpads and game controllers. While the remote streams, BTLEServer is
stopped at the breakpoint 50 times a second while the frame is copied (a few milliseconds each).
That can add latency or short stalls to other Bluetooth LE devices during a session. If the tap or
lldb dies uncleanly (crash, `kill -9`) while BTLEServer is stopped or the breakpoint is still set,
BTLEServer can hang or crash; launchd restarts it, and every device it serves disconnects and
reconnects. The tap cleans up (removes the breakpoint and detaches) only on a normal stop
(SIGTERM / SIGINT, as `launchctl bootout` and `uninstall.sh` send). The daemon also runs
the developer tools' `python3` and lldb as root: if your Xcode or Command Line Tools install is
writable by a non-root user, code running as that user could get root through it.

**It breaks on macOS updates, and a wrong offset could crash BTLEServer.** The hook address is
specific to each BTLEServer build. Most macOS updates are likely to change it; the tap then does
not hook at all and the remote microphone stops working until the new offset is added with
`research/find_hook.py`. The tap checks two instruction words before hooking, which catches most
wrong entries, but it cannot prove that the registers still mean "data pointer" and "length". A
wrong `BUILDS` entry can make the tap read the wrong memory or make BTLEServer crash. Only add
entries you produced yourself with `find_hook.py`; an entry tells a root debugger where to stop a
system daemon.

**Privacy.**
- One tap makes the remote stream its microphone for minutes, not only while the key is held,
  and possibly well after you stopped speaking.
- The agent decodes and plays the remote's audio into BlackHole **whenever the remote streams**,
  not only during a session. A session only decides whether BlackHole is the default input. Any
  app that records from "BlackHole 2ch" directly, or that keeps recording from the default input
  during a session, hears the remote, including what it picks up across the room.
- Frames go from the tap to the agent over the unix datagram socket
  `/var/tmp/siri-remote-mic.sock`. The agent creates it with mode `0600`, owned by your user, so
  other non-root users cannot send to it. The tap sends only if the path is a socket owned by the
  uid recorded at install, so another user cannot pre-create the path to receive the audio (they
  could, however, keep the agent from starting, because `/var/tmp` is shared). Any process
  running as root, or as your own user (which can replace the socket), can receive the audio or
  inject fake frames.
- The installed jobs send nothing over the network and write no audio to disk; their logs contain
  events and frame counts only. (The research capture tools do write raw frames and WAV files to
  `research/out/`.)

**The default input is switched for the whole system.** During a session every app that uses
the default input gets the remote instead of your microphone. If the agent is killed uncleanly
during a session, BlackHole can stay the default input until the agent starts again (it restores
it at startup) or you change it in System Settings → Sound. The agent fights Core Audio's
fallback to BlackHole and AirPods automatic switching: when the default input becomes BlackHole
outside a session it switches back, at most 3 times in 10 s, then gives up and logs it. Expect
occasional surprises when AirPods connect or disconnect during a session.

**An unanswered Microphone prompt blocks audio.** Right after installing, a pending permission
prompt for the agent can make other apps' audio hang until it is answered (see
[Microphone permission](#microphone-permission)).

## Limitations

- Apple Silicon only; one BTLEServer build (macOS 27.2.1, arm64e slice) is known. BTLEServer
  also contains an `arm64e.x1` slice with a different UUID; a Mac that loads that slice needs its
  own entry even on the same macOS version.
- Only the 3rd-generation (USB-C, `0x0315`) remote is matched. The PushToTalk code is known to
  apply to product IDs `0x314`–`0x316`; other models are untested.
- Only fully disabled SIP was tested. Whether a partial SIP configuration is enough is unknown.
- Audio quality is that of the remote: wideband Opus (CELT, up to 8 kHz audio bandwidth), mono,
  decoded at 48 kHz and duplicated to both BlackHole channels. Latency is roughly the 40 ms
  jitter buffer plus Bluetooth and per-frame debugger overhead; not measured end to end.
- A session is toggled by the agent, and dictation (⌘D) is toggled by the app. If one of them
  misses a press, they get out of step until the next session.
- One user per Mac: the tap sends to the user who installed it.
- No GUI; configuration is by environment variables at install time and by editing the sources.
- The remote can be paired with either the Mac or the Apple TV, not both.

## Status

Works daily for the author on macOS 27.2.1 (26B131), BTLEServer build
`69FBEDC9-272A-33A7-8C17-23BA00C0703A` (arm64e), for dictation into Claude Desktop voice (⌘D). The
installer in this repository is a cleaned-up version of the author's setup; the install path for
a fresh Mac (in particular the Microphone permission flow) has not been tested on a second
machine yet. Reports and new `BUILDS` entries are welcome.

## Upstream

On Linux the remote's microphone already works:
[azais-corentin/siri-remote](https://github.com/azais-corentin/siri-remote) talks to it over
BlueZ and republishes it as a PipeWire source, and documents the `0xFA` payload. What is
macOS-specific here is only the route to the bytes (BTLEServer keeps them).

Contributed back:
- the payload layout and a report-ID fix to the packet docs of
  [Yanndroid/siri-remote-lkm](https://github.com/Yanndroid/siri-remote-lkm);
- to azais-corentin/siri-remote, the observation that with a macOS host the remote keeps
  streaming after a single short press, and the `0x99` PushToTalk feature report.

## Credits

- [Yanndroid/siri-remote-lkm](https://github.com/Yanndroid/siri-remote-lkm): Linux driver and
  packet documentation for the Siri Remote, the starting point for the report IDs.
- [Jack-R1/SiriRemoteDriver](https://github.com/Jack-R1/SiriRemoteDriver) (Windows filter
  driver) and [Jack-R1/SiriRemoteVoiceDecoder](https://github.com/Jack-R1/SiriRemoteVoiceDecoder)
  (macOS Opus voice decoder): earlier work on the 1st-generation remote's microphone.
- [azais-corentin/siri-remote](https://github.com/azais-corentin/siri-remote): Linux CLI for the
  3rd-generation remote over BLE, including its microphone as a PipeWire source.
- [BlackHole](https://github.com/ExistentialAudio/BlackHole) by Existential Audio: the loopback
  audio device.
- [libopus](https://opus-codec.org/): the Opus decoder.

## License

MIT, see [LICENSE](LICENSE). Copyright (c) 2026 TINKPA.
