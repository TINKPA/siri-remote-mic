// Probe: set PushToTalk on the remote via AppleEmbeddedBluetoothDeviceManagement (sends feature 0x99=[1]).
// Usage: ptt prop 1|0     Build: swiftc -O ptt.swift -o ptt
import Foundation
import IOKit
let args = CommandLine.arguments
let on = args.count > 2 ? args[2] == "1" : true
var it: io_iterator_t = 0
IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleEmbeddedBluetoothDeviceManagement"), &it)
while case let s = IOIteratorNext(it), s != 0 {
  let pid = IORegistryEntryCreateCFProperty(s, "ProductID" as CFString, nil, 0)?.takeRetainedValue() as? Int
  guard pid == 0x315 else { continue }
  let r = IORegistryEntrySetCFProperties(s, ["PushToTalk": on] as CFDictionary)
  print(String(format: "setProperties PushToTalk=%@ -> 0x%x", on ? "true" : "false", r))
  let v = IORegistryEntryCreateCFProperty(s, "PushToTalk" as CFString, nil, 0)?.takeRetainedValue()
  print("now:", v ?? "nil" as CFString)
}
