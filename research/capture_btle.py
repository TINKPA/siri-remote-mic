#!/usr/bin/xcrun python3
"""One-off probe: attach lldb to BTLEServer and log what the Siri Remote sends.

Run as root (needs SIP off):  sudo research/capture.sh [seconds]
Breakpoints (resolved at runtime through the ObjC runtime, the binary is stripped):
  handleInputReport:reportLength:timestamp:  x2 = report bytes, x3 = length
  handleAudioData:dataLength:               x2 = data (pointer or NSData), x3 = length
Every hit is written as one JSON line to research/out/capture.jsonl. BTLEServer is paused
for a few ms per hit and always detached at the end, also on Ctrl-C.
"""
import json, os, sys, threading, time

sys.path.insert(0, os.popen("/usr/bin/lldb -P").read().strip())
import lldb  # noqa: E402

SECONDS = float(sys.argv[1]) if len(sys.argv) > 1 else 25
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out")
os.makedirs(OUT, exist_ok=True)
SELECTORS = ["handleInputReport:reportLength:timestamp:", "handleAudioData:dataLength:"]
CLASSES = ["HIDAppleSiriRemoteDevice", "HIDBluetoothDevice", "DoAPSiriRemoteDevice",
           "DoAPDevice", "DoAPSiri", "DoAPAudioRelay", "DoAPClientService"]

pid = int(os.popen("/usr/bin/pgrep -x BTLEServer").read().split()[0])
dbg = lldb.SBDebugger.Create()
dbg.SetAsync(False)
target = dbg.CreateTarget("")
err = lldb.SBError()
proc = target.AttachToProcessWithID(dbg.GetListener(), pid, err)
if not err.Success():
    sys.exit(f"attach failed: {err}")
print(f"attached to BTLEServer pid {pid}", flush=True)

def ev(expr):
    v = target.EvaluateExpression(expr)
    return v.GetValueAsUnsigned() if v.GetError().Success() else 0

imps = {}  # address -> (class, selector)
try:
    th = proc.GetSelectedThread()
    for sel in SELECTORS:
        for cls in CLASSES:
            imp = ev(f'(unsigned long)method_getImplementation((void *)class_getInstanceMethod('
                     f'(void *)objc_getClass("{cls}"), (void *)sel_registerName("{sel}")))')
            imp &= 0x0000000FFFFFFFFF  # strip PAC bits
            if imp and imp not in imps:
                imps[imp] = (cls, sel)
    if not imps:
        raise SystemExit("no hook target found")
    for a, (c, s) in imps.items():
        target.BreakpointCreateByAddress(a)
        print(f"breakpoint -[{c} {s}] at {a:#x}", flush=True)

    deadline = time.time() + SECONDS
    threading.Timer(SECONDS, proc.SendAsyncInterrupt).start()
    n = 0
    with open(os.path.join(OUT, "capture.jsonl"), "w") as f:
        print(f"capturing {SECONDS:.0f} s — hold the Siri key and speak now", flush=True)
        while time.time() < deadline:
            proc.Continue()
            if proc.GetState() != lldb.eStateStopped:
                break
            for t in proc.threads:
                if t.GetStopReason() != lldb.eStopReasonBreakpoint:
                    continue
                fr = t.GetFrameAtIndex(0)
                pc = fr.GetPC() & 0x0000000FFFFFFFFF
                cls, sel = imps.get(pc, ("?", "?"))
                x2 = fr.FindRegister("x2").GetValueAsUnsigned()
                x3 = fr.FindRegister("x3").GetValueAsUnsigned()
                rec = {"t": time.time(), "sel": sel, "cls": cls, "x2": hex(x2), "x3": x3}
                e = lldb.SBError()
                if 0 < x3 <= 1024:
                    data = proc.ReadMemory(x2 & 0x0000FFFFFFFFFFFF, x3, e)
                    rec["hex"] = data.hex() if e.Success() else None
                if not rec.get("hex"):  # maybe an NSData*
                    rec["nsdata_len"] = ev(f"(unsigned long)[(id){x2:#x} length]")
                    if 0 < rec["nsdata_len"] <= 1024:
                        p = ev(f"(unsigned long)[(id){x2:#x} bytes]")
                        data = proc.ReadMemory(p, rec["nsdata_len"], e)
                        rec["hex"] = data.hex() if e.Success() else None
                f.write(json.dumps(rec) + "\n")
                n += 1
                if n % 50 == 0:
                    print(f"  {n} hits", flush=True)
        print(f"done: {n} hits -> {OUT}/capture.jsonl", flush=True)
finally:
    target.DeleteAllBreakpoints()
    if proc.GetState() == lldb.eStateRunning:
        proc.Stop()
    proc.Detach()
    print("detached; BTLEServer running normally", flush=True)
    # Hand the output (raw audio) to the user who ran sudo instead of making it world-writable.
    uid, gid = int(os.environ.get("SUDO_UID", -1)), int(os.environ.get("SUDO_GID", -1))
    for p in (OUT, os.path.join(OUT, "capture.jsonl")):
        if os.path.exists(p) and uid >= 0:
            os.chown(p, uid, gid)
