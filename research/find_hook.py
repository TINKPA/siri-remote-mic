#!/usr/bin/xcrun python3
"""Locate the tap's hook in the running BTLEServer (root, SIP off; once per BTLEServer build).

Prints the image UUID, base and IMP offset of -[HIDAppleSiriRemoteDevice handleAudioData:dataLength:]
and its first instructions. If the instruction at +0x00 is `pacibsp` and the one at +0x14 is
`mov x20, x3` (0xaa0303f4), it also prints the line to add to BUILDS in remote-mic/tap.py.

    sudo research/find_hook.py
"""
import os, sys
sys.path.insert(0, os.popen("/usr/bin/lldb -P").read().strip())
import lldb  # noqa: E402

PACIBSP, HOOK_INSN = 0xD503237F, 0xAA0303F4
if os.geteuid() != 0:
    sys.exit("run as root: sudo research/find_hook.py")
pids = os.popen("/usr/bin/pgrep -x BTLEServer").read().split()
if not pids:
    sys.exit("BTLEServer is not running")
d = lldb.SBDebugger.Create(); d.SetAsync(False)
t = d.CreateTarget(""); e = lldb.SBError()
p = t.AttachToProcessWithID(d.GetListener(), int(pids[0]), e)
if not e.Success():
    sys.exit(f"attach failed: {e} (is SIP disabled? csrutil status)")
try:
    m = [m for m in t.modules if m.file.basename == "BTLEServer"][0]
    base = m.GetObjectFileHeaderAddress().GetLoadAddress(t)
    v = t.EvaluateExpression('(unsigned long)method_getImplementation((void *)class_getInstanceMethod('
                             '(void *)objc_getClass("HIDAppleSiriRemoteDevice"), (void *)sel_registerName("handleAudioData:dataLength:")))')
    imp = v.GetValueAsUnsigned() & 0xFFFFFFFFF   # strip PAC bits
    if not imp:
        sys.exit("-[HIDAppleSiriRemoteDevice handleAudioData:dataLength:] not found in this build")
    uuid, off = m.GetUUIDString(), imp - base
    print(f"uuid {uuid} base {base:#x} imp {imp:#x} offset {off:#x}")
    words = {}
    for i in t.ReadInstructions(lldb.SBAddress(imp, t), 12):
        rel = i.GetAddress().GetLoadAddress(t) - imp
        words[rel] = i.GetData(t).uint32[0]
        print(f"  +{rel:#04x} {i.GetMnemonic(t)} {i.GetOperands(t)}  ; {words[rel]:#010x}")
    if words.get(0) == PACIBSP and words.get(0x14) == HOOK_INSN:
        print("\nAdd to BUILDS in remote-mic/tap.py:")
        print(f'    "{uuid}": {off:#x} + 0x14,')
    else:
        print("\nThe prologue differs from the known build (pacibsp at +0x00, mov x20, x3 at +0x14).\n"
              "Do not add an entry: the hook point and its registers (x2 = data, x3 = length) need re-checking.")
finally:
    p.Detach()
