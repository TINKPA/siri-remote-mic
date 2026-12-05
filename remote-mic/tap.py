#!/usr/bin/xcrun python3
"""siri-remote-mic tap (root, SIP off): copy the Siri Remote's microphone frames out of BTLEServer.

BTLEServer receives the remote's audio (Report 0xFA, 99-byte frames, one Opus packet each)
in -[HIDAppleSiriRemoteDevice handleAudioData:dataLength:] and gives it only to Siri.
This daemon attaches lldb (Apple's debugserver) and breaks on the instruction
`mov x20, x3` inside that method, where x2 = frame pointer and x3 = length; on each hit it
copies the frame to the user agent's datagram socket and continues at once.
A home-grown Mach exception handler is not possible: the kernel kills any non-Apple
process that calls thread_set_state on BTLEServer's threads (EXC_GUARD THREAD_SET_STATE).
On SIGTERM the breakpoint is removed and BTLEServer detached.

Frames are only sent if SOCK_PATH is a socket owned by SIRI_REMOTE_MIC_UID (set by install.sh
to the installing user's uid), so another local user cannot pre-create the path and receive audio.
"""
import os, signal, socket, stat, sys, threading, time

sys.path.insert(0, os.popen("/usr/bin/lldb -P").read().strip())
import lldb  # noqa: E402

SOCK_PATH = "/var/tmp/siri-remote-mic.sock"  # must match SOCK_PATH in agent.swift
SOCK_UID = int(os.environ["SIRI_REMOTE_MIC_UID"]) if os.environ.get("SIRI_REMOTE_MIC_UID") else None
# BTLEServer build UUID (of the slice that is loaded) -> offset of `mov x20, x3` from the image base
# (research/find_hook.py prints the IMP offset; the hook is IMP offset + 0x14).
BUILDS = {
    # macOS 27.2.1 (26B131), arm64e slice
    "69FBEDC9-272A-33A7-8C17-23BA00C0703A": 0x32718 + 0x14,
}
HOOK_INSN, PACIBSP = 0xAA0303F4, 0xD503237F

# SIGTERM/SIGINT are taken by a watcher thread with sigwait: a Python signal handler would
# not run while the main thread is blocked inside proc.Continue().
stop = False
current = None  # the attached SBProcess
signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM, signal.SIGINT})
def watcher():
    global stop
    signal.sigwait({signal.SIGTERM, signal.SIGINT})
    stop = True
    if current is not None:
        current.SendAsyncInterrupt()
threading.Thread(target=watcher, daemon=True).start()

def log(s):
    print(time.strftime("%F %T"), s, flush=True)

def pid_of(name):
    out = os.popen(f"/usr/bin/pgrep -x {name}").read().split()
    return int(out[0]) if out else 0

sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
sock_warned = False

def sock_ok():
    """SOCK_PATH exists, is a socket, and (if SOCK_UID is set) belongs to that user."""
    global sock_warned
    try:
        st = os.lstat(SOCK_PATH)
    except OSError:
        return False                                 # agent not running
    ok = stat.S_ISSOCK(st.st_mode) and (SOCK_UID is None or st.st_uid == SOCK_UID)
    if not ok and not sock_warned:
        log(f"{SOCK_PATH} is not a socket owned by uid {SOCK_UID} (owner {st.st_uid}); not sending audio")
    sock_warned = not ok
    return ok

UNKNOWN_BUILD = """unknown BTLEServer build {uuid}; not hooking (retrying every 5 min).
  The hook offset is specific to each BTLEServer build, and this build is not in BUILDS.
  To add it:
    1. sudo research/find_hook.py
    2. check that it prints `+0x00 pacibsp` and `+0x14 mov x20, x3` (0xaa0303f4);
       if the instructions differ, the method changed and the hook needs new research
    3. add the line it prints to BUILDS in remote-mic/tap.py, then run remote-mic/install.sh"""

def session(pid):
    global current
    dbg = lldb.SBDebugger.Create()
    dbg.SetAsync(False)
    target = dbg.CreateTarget("")
    err = lldb.SBError()
    proc = target.AttachToProcessWithID(dbg.GetListener(), pid, err)
    if not err.Success():
        log(f"attach {pid} failed: {err} (is SIP disabled? csrutil status)")
        return 5
    try:
        mod = next((m for m in target.modules if m.file.basename == "BTLEServer"), None)
        uuid = mod.GetUUIDString() if mod else "?"
        if uuid not in BUILDS:
            log(UNKNOWN_BUILD.format(uuid=uuid))
            return 300
        base = mod.GetObjectFileHeaderAddress().GetLoadAddress(target)
        hook = base + BUILDS[uuid]
        e = lldb.SBError()
        words = proc.ReadMemory(hook - 0x14, 0x18, e)
        if not e.Success() or int.from_bytes(words[:4], "little") != PACIBSP \
                or int.from_bytes(words[0x14:], "little") != HOOK_INSN:
            log(f"hook instruction mismatch at {hook:#x} for build {uuid}; not hooking. "
                "The BUILDS entry is wrong: re-run research/find_hook.py")
            return 300
        target.BreakpointCreateByAddress(hook)
        current = proc
        log(f"hooked BTLEServer pid {pid} build {uuid} at {hook:#x}")
        frames, logged, sent_log = 0, 0, time.time()
        while not stop:
            proc.Continue()
            st = proc.GetState()
            if st in (lldb.eStateExited, lldb.eStateDetached, lldb.eStateCrashed, lldb.eStateInvalid):
                log(f"BTLEServer state {st}; re-attaching")
                return 2
            for th in proc.threads:
                if th.GetStopReason() != lldb.eStopReasonBreakpoint:
                    continue
                fr = th.GetFrameAtIndex(0)
                p = fr.FindRegister("x2").GetValueAsUnsigned() & 0xFFFFFFFFFFFF
                n = fr.FindRegister("x3").GetValueAsUnsigned()
                if 0 < n <= 512:
                    data = proc.ReadMemory(p, n, e)
                    if e.Success() and sock_ok():
                        try:
                            sock.sendto(data, SOCK_PATH)
                        except OSError:
                            pass                 # agent not running: drop
                        frames += 1
            if frames != logged and time.time() - sent_log > 10:
                log(f"frames {frames}")
                logged, sent_log = frames, time.time()
        return 0
    finally:
        current = None
        target.DeleteAllBreakpoints()
        if proc.GetState() == lldb.eStateRunning:
            proc.Stop()
        if proc.IsValid() and proc.GetState() not in (lldb.eStateExited, lldb.eStateDetached):
            proc.Detach()
            log("detached from BTLEServer")
        lldb.SBDebugger.Destroy(dbg)

if os.geteuid() != 0:
    sys.exit("must run as root")
while not stop:
    pid = pid_of("BTLEServer")
    wait = session(pid) if pid else 2
    for _ in range(wait * 10):
        if stop:
            break
        time.sleep(0.1)
