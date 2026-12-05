// Probe: print every input report and value from all HID interfaces of the remote (004C:0315).
// Build: swiftc -O rawlisten.swift -o rawlisten
import Foundation
import IOKit.hid
func log(_ s: String) { print(String(format: "%.3f ", Date().timeIntervalSince1970) + s); fflush(stdout) }
let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x4C, kIOHIDProductIDKey: 0x315] as CFDictionary)
var bufs: [UnsafeMutablePointer<UInt8>] = []
func p(_ d: IOHIDDevice, _ k: String) -> Any? { IOHIDDeviceGetProperty(d, k as CFString) }
IOHIDManagerRegisterDeviceMatchingCallback(mgr, { _, _, _, dev in
  let up = p(dev, kIOHIDPrimaryUsagePageKey) as? Int ?? -1, us = p(dev, kIOHIDPrimaryUsageKey) as? Int ?? -1
  let tag = String(format: "%02X:%02X", up, us)
  let maxIn = p(dev, kIOHIDMaxInputReportSizeKey) as? Int ?? 64
  let desc = (p(dev, kIOHIDReportDescriptorKey) as? Data).map { $0.map { String(format: "%02x", $0) }.joined() } ?? "-"
  log("MATCH \(tag) transport=\(p(dev, kIOHIDTransportKey) ?? "-") maxIn=\(maxIn) maxOut=\(p(dev, kIOHIDMaxOutputReportSizeKey) ?? "-") maxFeat=\(p(dev, kIOHIDMaxFeatureReportSizeKey) ?? "-") desc=\(desc)")
  let n = max(maxIn, 512)
  let b = UnsafeMutablePointer<UInt8>.allocate(capacity: n); bufs.append(b)
  let ctx = Unmanaged.passRetained(tag as NSString).toOpaque()
  IOHIDDeviceRegisterInputReportCallback(dev, b, n, { ctx, _, _, _, rid, rep, len in
    let tag = Unmanaged<NSString>.fromOpaque(ctx!).takeUnretainedValue()
    let hex = (0..<min(len, 24)).map { String(format: "%02x", rep[$0]) }.joined(separator: " ")
    log("RPT \(tag) id=\(rid) len=\(len) \(hex)")
  }, ctx)
  IOHIDDeviceRegisterInputValueCallback(dev, { ctx, _, _, v in
    let e = IOHIDValueGetElement(v)
    let tag = Unmanaged<NSString>.fromOpaque(ctx!).takeUnretainedValue()
    log(String(format: "VAL %@ %X:%X rid=%d = %ld (bytes %d)", tag, IOHIDElementGetUsagePage(e), IOHIDElementGetUsage(e), IOHIDElementGetReportID(e), IOHIDValueGetIntegerValue(v), IOHIDValueGetLength(v)))
  }, ctx)
}, nil)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
let r = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
log("open=\(String(format: "0x%x", r))")
CFRunLoopRun()
