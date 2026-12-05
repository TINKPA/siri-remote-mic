// siri-remote-mic agent: play the Siri Remote's microphone into BlackHole 2ch.
//
// The root tap (tap.py) sends each 99-byte remote audio frame as a datagram to SOCK_PATH:
//   [0..1] ignore  [2..3] seq u16 LE  [4] Opus length N  [5..5+N) Opus packet (20 ms, mono)
// This agent runs as the logged-in user. It decodes the frames with libopus at 48 kHz and
// writes stereo float into the BlackHole output. A tap of the Siri key starts a session
// (BlackHole becomes the default input), the next tap ends it (the previous input returns);
// a hold longer than HOLD_THRESHOLD is push-to-talk. Apps recording from the default input
// (e.g. Claude Desktop voice, Cmd+D) then hear the remote.
// It also sets the remote's PushToTalk mode so the Siri key reports the real hold.
//
// TCC: any IO on BlackHole (it has input streams) is a Microphone permission check, so this
// binary needs the Microphone grant (see README, "Microphone permission").
//
// Configuration (environment, all optional):
//   SIRI_REMOTE_MIC_BLACKHOLE_UID  Core Audio device UID of the loopback device (BlackHole2ch_UID)
//   SIRI_REMOTE_MIC_LIBOPUS        path to libopus.dylib (default: Homebrew, Apple Silicon or Intel)
// Build: swiftc -O agent.swift -o siri-remote-mic   (install.sh also embeds an Info.plist)
import AudioToolbox
import CoreAudio
import Foundation
import IOKit
import IOKit.hid

let env = ProcessInfo.processInfo.environment
let SOCK_PATH = "/var/tmp/siri-remote-mic.sock"  // must match SOCK_PATH in tap.py
let BLACKHOLE_UID = env["SIRI_REMOTE_MIC_BLACKHOLE_UID"] ?? "BlackHole2ch_UID"
let STOP_DELAY = 0.6              // seconds after the stop press before the old input returns
let HOLD_THRESHOLD = 0.6          // a press held this long is push-to-talk (release = stop)
let IDLE_TIMEOUT = 3.0            // end a session when the remote sends nothing for this long
let RATE = 48000.0, FRAME = 960   // 20 ms at 48 kHz

func log(_ s: String) { print("\(Date()) \(s)"); fflush(stdout) }

// MARK: libopus (Homebrew), loaded at runtime
typealias OpusCreate = @convention(c) (Int32, Int32, UnsafeMutablePointer<Int32>) -> OpaquePointer?
typealias OpusDecode = @convention(c) (OpaquePointer?, UnsafePointer<UInt8>?, Int32, UnsafeMutablePointer<Float>, Int32, Int32) -> Int32
typealias OpusCtl = @convention(c) (OpaquePointer?, Int32) -> Int32
let opusPaths = [env["SIRI_REMOTE_MIC_LIBOPUS"], "/opt/homebrew/lib/libopus.dylib", "/usr/local/lib/libopus.dylib"].compactMap { $0 }
func loadOpus() -> UnsafeMutableRawPointer {
    for path in opusPaths { if let h = dlopen(path, RTLD_NOW), dlsym(h, "opus_decoder_create") != nil { return h } }
    log("libopus not found (tried \(opusPaths.joined(separator: ", "))); brew install opus or set SIRI_REMOTE_MIC_LIBOPUS")
    exit(1)
}
let lib = loadOpus()
let opusCreate = unsafeBitCast(dlsym(lib, "opus_decoder_create"), to: OpusCreate.self)
let opusDecode = unsafeBitCast(dlsym(lib, "opus_decode_float"), to: OpusDecode.self)
let opusCtl = unsafeBitCast(dlsym(lib, "opus_decoder_ctl"), to: OpusCtl.self)
var opusErr: Int32 = 0
let decoder = opusCreate(Int32(RATE), 1, &opusErr)
let OPUS_RESET_STATE: Int32 = 4028

// MARK: ring buffer of interleaved stereo float, shared with the render thread
final class Ring {
    private var buf = [Float](repeating: 0, count: 48000 * 2)   // 0.5 s stereo
    private var r = 0, w = 0, count = 0, primed = false
    private let lock = NSLock()
    func reset() { lock.lock(); r = 0; w = 0; count = 0; primed = false; lock.unlock() }
    func write(_ mono: UnsafePointer<Float>, _ n: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            if count == buf.count { r = (r + 2) % buf.count; count -= 2 }   // drop oldest
            buf[w] = mono[i]; buf[w + 1] = mono[i]; w = (w + 2) % buf.count; count += 2
        }
        if count >= FRAME * 2 * 2 { primed = true }                          // 40 ms jitter buffer
    }
    func read(_ out: UnsafeMutablePointer<Float>, _ samples: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<samples {
            if primed && count > 0 { out[i] = buf[r]; r = (r + 1) % buf.count; count -= 1 }
            else { out[i] = 0; primed = false }
        }
    }
}
let ring = Ring()

// MARK: Core Audio helpers
func prop<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: inout T,
             scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> OSStatus {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<T>.size)
    return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value)
}
func deviceForUID(_ uid: String) -> AudioDeviceID? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
    for id in ids {
        var cf: Unmanaged<CFString>?
        if prop(id, kAudioDevicePropertyDeviceUID, &cf) == noErr, let s = cf?.takeRetainedValue() as String?, s == uid { return id }
    }
    return nil
}
func defaultInput() -> AudioDeviceID {
    var id = AudioDeviceID(0); _ = prop(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, &id); return id
}
func setDefaultInput(_ dev: AudioDeviceID) {
    var id = dev
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let r = AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id)
    if r != noErr { log("set default input \(dev) failed: \(r)") }
}
func isAlive(_ dev: AudioDeviceID) -> Bool {
    var alive: UInt32 = 0
    return prop(dev, kAudioDevicePropertyDeviceIsAlive, &alive) == noErr && alive != 0
}
// Where to send the default input back to: the one saved at Siri-down if it still exists,
// else the built-in microphone (Core Audio's own fallback is BlackHole once it has been chosen).
func restoreTarget() -> AudioDeviceID? {
    if savedInput != 0, isAlive(savedInput) { return savedInput }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
    for id in ids {
        var t: UInt32 = 0, streams: UInt32 = 0
        var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &streams)
        if streams > 0, prop(id, kAudioDevicePropertyTransportType, &t) == noErr, t == kAudioDeviceTransportTypeBuiltIn { return id }
    }
    return nil
}
func name(_ dev: AudioDeviceID) -> String {
    var cf: Unmanaged<CFString>?
    return prop(dev, kAudioObjectPropertyName, &cf) == noErr ? (cf?.takeRetainedValue() as String? ?? "?") : "?"
}

// MARK: output unit bound to BlackHole
var outputUnit: AudioUnit?
func startOutput(_ dev: AudioDeviceID) {
    var desc = AudioComponentDescription(componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
                                         componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
    guard let comp = AudioComponentFindNext(nil, &desc) else { fatalError("no HAL output") }
    var unit: AudioUnit?
    AudioComponentInstanceNew(comp, &unit)
    guard let u = unit else { fatalError("AudioComponentInstanceNew") }
    var d = dev
    AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &d, UInt32(MemoryLayout<AudioDeviceID>.size))
    var fmt = AudioStreamBasicDescription(mSampleRate: RATE, mFormatID: kAudioFormatLinearPCM,
                                          mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                          mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2,
                                          mBitsPerChannel: 32, mReserved: 0)
    AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))
    var cb = AURenderCallbackStruct(inputProc: { _, _, _, _, frames, ioData in
        guard let abl = UnsafeMutableAudioBufferListPointer(ioData), let p = abl[0].mData else { return noErr }
        ring.read(p.assumingMemoryBound(to: Float.self), Int(frames) * 2)
        return noErr
    }, inputProcRefCon: nil)
    AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, UInt32(MemoryLayout<AURenderCallbackStruct>.size))
    let e1 = AudioUnitInitialize(u), e2 = AudioOutputUnitStart(u)
    log("output -> \(name(dev)) init=\(e1) start=\(e2)")
    outputUnit = u
}

// MARK: Siri key -> default input switching
var savedInput: AudioDeviceID = 0
var restoreWork: DispatchWorkItem?
var pressFrames = 0
var active = false      // a session is on: BlackHole is the default input
var downAt = Date.distantPast
var lastFrameAt = Date.distantPast
var reasserts: [Date] = []
// If a key mapper also sends Cmd+D on the Siri key (keys/), that toggles Claude voice in step. So a tap toggles a
// session (tap = start, next tap = stop) and a long hold is push-to-talk (release = stop).
// The remote keeps streaming after a tap, so the session is not tied to the key being down.
func siri(_ down: Bool) {
    guard let bh = deviceForUID(BLACKHOLE_UID) else { log("BlackHole not found"); return }
    if down {
        downAt = Date()
        if active && restoreWork == nil { log("Siri down: stop"); endSession(after: STOP_DELAY); return }
        restoreWork?.cancel(); restoreWork = nil
        if active { log("Siri down: session continues"); return }
        active = true
        let cur = defaultInput()
        if cur != bh { savedInput = cur; setDefaultInput(bh) }
        ring.reset(); _ = opusCtl(decoder, OPUS_RESET_STATE); lastSeq = nil; pressFrames = 0
        lastFrameAt = Date()
        log("Siri down: start, input \(name(cur)) -> \(name(bh))")
    } else {
        let held = Date().timeIntervalSince(downAt)
        if active && restoreWork == nil && held >= HOLD_THRESHOLD {
            log(String(format: "Siri up after %.1fs hold: stop", held)); endSession(after: STOP_DELAY)
        }
        setPushToTalk(quiet: true)          // the remote sometimes drops back to 0.2 s pulses
    }
}

func endSession(after delay: Double) {
    guard let bh = deviceForUID(BLACKHOLE_UID) else { return }
    restoreWork?.cancel()
    let w = DispatchWorkItem {
        restoreWork = nil
        active = false
        if defaultInput() == bh, let t = restoreTarget() { setDefaultInput(t) }
        log("restored input \(name(defaultInput())) (\(pressFrames) frames this session)")
    }
    restoreWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
}

// Safety net: if the remote stops sending (out of range, it timed out), end the session.
func startIdleWatch() {
    Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
        guard active, restoreWork == nil, Date().timeIntervalSince(lastFrameAt) > IDLE_TIMEOUT else { return }
        log("no audio for \(Int(IDLE_TIMEOUT))s: stop"); endSession(after: 0)
    }
}

// mediaremoted (AirPods auto-switching) clears an input chosen in code, and Core Audio then
// falls back to BlackHole. While Siri is not in use, put the saved input back (rate-limited).
func watchDefaultInput() {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { _, _ in
        guard !active, let bh = deviceForUID(BLACKHOLE_UID), defaultInput() == bh else { return }
        reasserts = reasserts.filter { $0.timeIntervalSinceNow > -10 }
        guard reasserts.count < 3 else { log("default input keeps returning to BlackHole; leaving it"); return }
        reasserts.append(Date())
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard !active, defaultInput() == bh, let t = restoreTarget() else { return }
            setDefaultInput(t); log("re-asserted input \(name(defaultInput()))")
        }
    }
}

// MARK: frames from the tap
var lastSeq: UInt16?
var pcm = [Float](repeating: 0, count: FRAME)
func handle(_ f: [UInt8]) {
    guard f.count >= 6 else { return }
    let seq = UInt16(f[2]) | UInt16(f[3]) << 8, n = Int(f[4])
    guard n > 0, 5 + n <= f.count, f[5] == 0xB8 else { return }
    if let l = lastSeq {
        let gap = Int(seq &- l &- 1)
        if gap > 0 && gap <= 4 {               // packet-loss concealment
            for _ in 0..<gap { let k = opusDecode(decoder, nil, 0, &pcm, Int32(FRAME), 0); if k > 0 { ring.write(pcm, Int(k)) } }
        }
    }
    lastSeq = seq
    let k = f.withUnsafeBufferPointer { opusDecode(decoder, $0.baseAddress! + 5, Int32(n), &pcm, Int32(FRAME), 0) }
    lastFrameAt = Date()
    if k > 0 { ring.write(pcm, Int(k)); pressFrames += 1 }
}

func startSocket() {
    unlink(SOCK_PATH)
    let fd = socket(AF_UNIX, SOCK_DGRAM, 0)
    var sa = sockaddr_un(); sa.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &sa.sun_path) { p in SOCK_PATH.utf8CString.withUnsafeBytes { p.copyMemory(from: $0) } }
    let r = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    if r != 0 { fatalError("bind \(SOCK_PATH): \(String(cString: strerror(errno)))") }
    chmod(SOCK_PATH, 0o600)                   // only root (the tap) and this user can send
    Thread {
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n > 0 { let f = Array(buf[0..<n]); DispatchQueue.main.async { handle(f) } }
        }
    }.start()
    log("listening on \(SOCK_PATH)")
}

// MARK: remote: PushToTalk + Siri key
func setPushToTalk(quiet: Bool = false) {
    var it: io_iterator_t = 0
    IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleEmbeddedBluetoothDeviceManagement"), &it)
    while case let s = IOIteratorNext(it), s != 0 {
        if IORegistryEntryCreateCFProperty(s, "ProductID" as CFString, nil, 0)?.takeRetainedValue() as? Int == 0x315 {
            let r = IORegistryEntrySetCFProperties(s, ["PushToTalk": true] as CFDictionary)
            if !quiet || r != 0 { log("PushToTalk on: \(r)") }
        }
        IOObjectRelease(s)
    }
}
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x4C, kIOHIDProductIDKey: 0x315,
                                    kIOHIDPrimaryUsagePageKey: 0x0C, kIOHIDPrimaryUsageKey: 0x01] as CFDictionary)
func onMatch(_: UnsafeMutableRawPointer?, _: IOReturn, _: UnsafeMutableRawPointer?, _: IOHIDDevice) {
    log("remote connected"); DispatchQueue.main.asyncAfter(deadline: .now() + 1) { setPushToTalk() }
}
func onValue(_: UnsafeMutableRawPointer?, _: IOReturn, _: UnsafeMutableRawPointer?, _ v: IOHIDValue) {
    let e = IOHIDValueGetElement(v)
    if IOHIDElementGetUsagePage(e) == 0x0C && IOHIDElementGetUsage(e) == 0x04 { siri(IOHIDValueGetIntegerValue(v) != 0) }
}
IOHIDManagerRegisterDeviceMatchingCallback(mgr, onMatch, nil)
IOHIDManagerRegisterInputValueCallback(mgr, onValue, nil)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))

if deviceForUID(BLACKHOLE_UID) == nil { log("no audio device with UID \(BLACKHOLE_UID): is BlackHole 2ch installed?"); exit(1) }
startOutput(deviceForUID(BLACKHOLE_UID)!)
startSocket()
watchDefaultInput()
startIdleWatch()
if let bh = deviceForUID(BLACKHOLE_UID), defaultInput() == bh, let t = restoreTarget() {
    setDefaultInput(t); log("startup: default input was BlackHole -> \(name(t))")
}
Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in setPushToTalk(quiet: true) }
let sigsrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
signal(SIGTERM, SIG_IGN)
sigsrc.setEventHandler {
    if let bh = deviceForUID(BLACKHOLE_UID), defaultInput() == bh, let t = restoreTarget() { setDefaultInput(t) }
    exit(0)
}
sigsrc.resume()
CFRunLoopRun()
