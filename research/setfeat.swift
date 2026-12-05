// Probe: send a feature report to one HID interface of the remote (004C:0315).
// Build: swiftc -O setfeat.swift -o setfeat
// Usage: setfeat <usagePage hex> <usage hex> <reportID hex> <bytes hex...>
import Foundation
import IOKit.hid
let a = CommandLine.arguments
let up = Int(a[1], radix: 16)!, us = Int(a[2], radix: 16)!, rid = Int(a[3], radix: 16)!
let bytes = a.dropFirst(4).map { UInt8($0, radix: 16)! }
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x4C, kIOHIDProductIDKey: 0x315, kIOHIDPrimaryUsagePageKey: up, kIOHIDPrimaryUsageKey: us] as CFDictionary)
IOHIDManagerOpen(mgr, 0)
for d in (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> ?? []) {
  var b = bytes
  let r = IOHIDDeviceSetReport(d, kIOHIDReportTypeFeature, CFIndex(rid), &b, b.count)
  print(String(format: "%02X:%02X feature id=%02X %@ -> 0x%x", up, us, rid, bytes.map { String(format: "%02x", $0) }.joined(), r))
}
