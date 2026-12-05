// Probe: GetReport(feature and input, id 0xFF) on every HID interface of the remote (004C:0315).
// Build: swiftc -O getfeat.swift -o getfeat
import Foundation
import IOKit.hid
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x4C, kIOHIDProductIDKey: 0x315] as CFDictionary)
IOHIDManagerOpen(mgr, 0)
for d in (IOHIDManagerCopyDevices(mgr) as! Set<IOHIDDevice>) {
  let up = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as! Int, us = IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as! Int
  for (t, n) in [(kIOHIDReportTypeFeature, "feat"), (kIOHIDReportTypeInput, "in")] {
    var buf = [UInt8](repeating: 0, count: 256); var len = buf.count
    let r = IOHIDDeviceGetReport(d, t, 0xFF, &buf, &len)
    print(String(format: "%02X:%02X %@ id=FF r=0x%x len=%d ", up, us, n, r, len) + buf.prefix(min(len, 48)).map { String(format: "%02x", $0) }.joined(separator: " "))
  }
}
