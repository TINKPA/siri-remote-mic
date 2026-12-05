// Probe: list the GATT services/characteristics CoreBluetooth exposes for connected peripherals
// (connects to every peripheral it finds for 10 s). Needs the Bluetooth permission.
// Result for the remote: Device Information, Battery and one vendor service; the HID service is hidden.
// Build: swiftc -O gatt.swift -o gatt
import CoreBluetooth
let cands = ["D31D8DEA-47DB-4796-A6B9-E38909CB34FF","8341F2B4-C013-4F04-8197-C4CDB42E26DC","9FBF120D-6301-42D9-8C58-25E699A21DBD","0188BF66-463A-405D-91FD-0B8940B92254","2BDCAEBE-8746-45DF-A841-96B840980FB7","2BDCAEBE-8746-45DF-A841-96B840980FB8","30E69638-3752-4FEB-A3AA-3226BCD05ACE","FE13","1812","180A","180F"].map { CBUUID(string: $0) }
class D: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
  var m: CBCentralManager!; var ps: [CBPeripheral] = []
  func centralManagerDidUpdateState(_ c: CBCentralManager) {
    print("state", c.state.rawValue); guard c.state == .poweredOn else { return }
    for u in cands { for p in c.retrieveConnectedPeripherals(withServices: [u]) { print("svc", u, "->", p.name ?? "?", p.identifier) ; if !ps.contains(p) { ps.append(p) } } }
    for p in ps where (p.name ?? "").localizedCaseInsensitiveContains("remote") || true { p.delegate = self; c.connect(p) }
  }
  func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) { print("connected", p.name ?? "?"); p.discoverServices(nil) }
  func peripheral(_ p: CBPeripheral, didDiscoverServices e: Error?) {
    print("services of", p.name ?? "?", e as Any)
    for s in p.services ?? [] { print("  S", s.uuid); p.discoverCharacteristics(nil, for: s) }
  }
  func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error e: Error?) {
    for ch in s.characteristics ?? [] { print("  ", p.name ?? "?", "S", s.uuid, "C", ch.uuid, "props", String(ch.properties.rawValue, radix: 16)) }
  }
}
let d = D(); d.m = CBCentralManager(delegate: d, queue: nil)
RunLoop.main.run(until: Date().addingTimeInterval(10))
