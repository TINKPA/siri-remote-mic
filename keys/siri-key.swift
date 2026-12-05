// siri-key: Siri Remote buttons -> keyboard shortcuts. By default only the Siri key -> Cmd+D
// (Claude Desktop voice). The shortcut mirrors the button: down on press, up on release, so
// holding works. Add more buttons to `map` below.
//
// Reads the remote with IOHIDManager and posts CGEvents, so this binary needs the Accessibility
// permission (System Settings > Privacy & Security > Accessibility).
// With remote-mic's agent running, the remote is in PushToTalk mode and the Siri key reports the
// real hold; without it the key sends ~0.2 s pulses however long it is held.
// Build: swiftc -O siri-key.swift -o siri-key
import ApplicationServices
import Foundation
import IOKit.hid

let VID = 0x004C, PID = 0x0315                     // Siri Remote, 3rd gen (USB-C)
func u(_ page: UInt64, _ usage: UInt64) -> UInt64 { (page << 32) | usage }

// (HID usage page, usage) -> (virtual key code, modifiers)
let map: [UInt64: (CGKeyCode, CGEventFlags)] = [
    u(0x0C, 0x04): (2, .maskCommand),              // Siri / mic        -> Cmd+D
    // u(0x0C, 0x80): (36, []),                    // clickpad centre   -> Return
    // u(0x01, 0x86): (53, []),                    // back <            -> Escape
    // u(0x0C, 0x42): (126, []),                   // clickpad up       -> Up   (43 down 125, 44 left 123, 45 right 124)
]

func log(_ s: String) { print("\(Date()) \(s)"); fflush(stdout) }
let src = CGEventSource(stateID: .hidSystemState)
let kCmd: CGKeyCode = 55

func post(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags) {
    guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return }
    e.flags = flags
    e.post(tap: .cghidEventTap)
}

func send(_ code: CGKeyCode, _ flags: CGEventFlags, down: Bool) {
    if flags.contains(.maskCommand) {              // press Command around the key, as a person would
        if down { post(kCmd, true, flags); post(code, true, flags) }
        else    { post(code, false, flags); post(kCmd, false, []) }
    } else { post(code, down, flags) }
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: VID, kIOHIDProductIDKey: PID] as CFDictionary)
IOHIDManagerRegisterInputValueCallback(mgr, { _, _, _, v in
    let el = IOHIDValueGetElement(v)
    let key = u(UInt64(IOHIDElementGetUsagePage(el)), UInt64(IOHIDElementGetUsage(el)))
    guard let (code, flags) = map[key] else { return }
    let down = IOHIDValueGetIntegerValue(v) != 0
    send(code, flags, down: down)
    log("0x\(String(key, radix: 16)) \(down ? "down" : "up")")
}, nil)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
log("open: \(IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone)))")
let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
log("accessibility trusted: \(trusted)\(trusted ? "" : " (grant it in System Settings > Privacy & Security > Accessibility, then restart)")")
RunLoop.main.run()
