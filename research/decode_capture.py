#!/usr/bin/env python3
"""Decode research/out/capture.jsonl (99-byte Siri Remote audio frames) to a WAV next to it.

Frame: [0..1] ignore, [2..3] seq u16 LE, [4] Opus length N, [5..5+N) Opus packet
(TOC 0xB8: CELT, 20 ms, mono). Decoded with Homebrew libopus at 16 kHz;
gaps in seq are filled with Opus packet-loss concealment.

    python3 research/decode_capture.py [capture.jsonl]
libopus: $SIRI_REMOTE_MIC_LIBOPUS, else Homebrew (/opt/homebrew or /usr/local).
"""
import ctypes, json, os, struct, sys, wave

RATE, FRAME = 16000, 320
here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "out")
src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "capture.jsonl")
dst = os.path.splitext(src)[0] + ".wav"

paths = [os.environ.get("SIRI_REMOTE_MIC_LIBOPUS"), "/opt/homebrew/lib/libopus.dylib", "/usr/local/lib/libopus.dylib"]
path = next((p for p in paths if p and os.path.exists(p)), None)
if not path:
    sys.exit("libopus not found: brew install opus, or set SIRI_REMOTE_MIC_LIBOPUS")
opus = ctypes.CDLL(path)
opus.opus_decoder_create.restype = ctypes.c_void_p
opus.opus_decode.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int32,
                             ctypes.POINTER(ctypes.c_int16), ctypes.c_int, ctypes.c_int]
err = ctypes.c_int()
dec = opus.opus_decoder_create(RATE, 1, ctypes.byref(err))
pcm = (ctypes.c_int16 * FRAME)()

frames = [bytes.fromhex(json.loads(l)["hex"]) for l in open(src) if '"hex": "' in l]
out, prev, lost, bad = bytearray(), None, 0, 0
for f in frames:
    seq, n = struct.unpack_from("<H", f, 2)[0], f[4]
    if n == 0 or 5 + n > len(f) or f[5] != 0xB8:
        bad += 1
        continue
    if prev is not None:
        for _ in range(min((seq - prev - 1) & 0xFFFF, 4)):  # PLC for small gaps
            lost += 1
            k = opus.opus_decode(dec, None, 0, pcm, FRAME, 0)
            out += bytes(memoryview(pcm).cast("B")[: 2 * max(k, 0)])
    prev = seq
    k = opus.opus_decode(dec, f[5:5 + n], n, pcm, FRAME, 0)
    if k < 0:
        bad += 1
        continue
    out += bytes(memoryview(pcm).cast("B")[: 2 * k])

with wave.open(dst, "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE); w.writeframes(out)
print(f"{len(frames)} frames, {lost} concealed, {bad} skipped -> {dst} ({len(out) / 2 / RATE:.2f} s)")
