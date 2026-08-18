#!/usr/bin/env bash
# measure-loudness.sh
#
# Measure what the correction chain actually does to the signal, and verify it
# is running at all. Auto-detects which of the two supported setups is live:
#
#   pipewire     native PipeWire filter-chain (the deployed setup). Captures the
#                chain's own input tap and the hardware sink's monitor, so the
#                DSP gain is measured directly - no bypass preset needed, and
#                none is possible (see below).
#   easyeffects  EasyEffects host. Loads each preset in turn and compares them
#                against the empty `Nothing` preset.
#
# Usage:
#   bash measure-loudness.sh [--backend auto|pipewire|easyeffects]
#                            [--presets "A B C"] [--tone HZ] [--level DBFS]
#
# Options:
#   --backend B        force a backend instead of auto-detecting
#   --presets "A B C"  easyeffects backend only: presets to compare
#                      (default: "Dolby-Game-Warm"; `Nothing` is always added
#                      first as the reference row)
#   --tone HZ          also run a THD+N measurement at this frequency
#   --level DBFS       test signal level, default -20 (RMS for noise,
#                      peak for the tone)
#
# NOTE: this makes audible noise. Nothing else should be playing, or the other
# stream leaks into the capture and invalidates the numbers.
#
# TWO THINGS THAT MAKE NAIVE MEASUREMENTS WRONG HERE
# --------------------------------------------------
# 1. A sink monitor is tapped AFTER the volume control. On this machine 60% =
#    -13.31 dB, and every captured level is that much lower than the signal the
#    DSP produced. The pipewire backend reads the sink volume and compensates;
#    if you measure by hand, do the same or compare only at identical volume.
#
# 2. Under the filter-chain there is no bypass to compare against. `filter.smart`
#    also intercepts streams that explicitly target the hardware sink, so
#    `pw-play --target <hw sink>` is processed too. That is why this script
#    measures the chain's input tap instead of looking for an unprocessed path.
#
# READ BEFORE TRUSTING THE THD+N COLUMN. The sink-monitor capture path has a
# large distortion+noise floor on some machines - on the ThinkBook 16 G8+ a
# 234 Hz tone played straight to the hardware sink, with no processing in the
# path at all, still measures ~6-10%. That floor swamps the differences between
# presets, and it drifts between sessions. A reference row is always printed
# first: treat it as zero and ignore any difference smaller than it. RMS
# loudness is a broadband measure and is not affected by this.

set -euo pipefail

BACKEND="auto"
PRESETS="Dolby-Game-Warm"
TONE=""
LEVEL="-20"
BYPASS="Nothing"   # easyeffects backend: always measured first, as the reference

while [[ $# -gt 0 ]]; do
    case "$1" in
        --backend) BACKEND="$2"; shift 2 ;;
        --presets) PRESETS="$2"; shift 2 ;;
        --tone)    TONE="$2";    shift 2 ;;
        --level)   LEVEL="$2";   shift 2 ;;
        --help|-h) sed -n '/^# Usage:/,/^set -e/{ /^#/{ s/^# \{0,1\}//; p } }' "$0"; exit 0 ;;
        *) echo "Unknown option: $1" >&2; exit 1 ;;
    esac
done

command -v pw-play   >/dev/null || { echo "pw-play not found (pipewire-audio)" >&2; exit 1; }
command -v pw-record >/dev/null || { echo "pw-record not found" >&2; exit 1; }
command -v pactl     >/dev/null || { echo "pactl not found (libpulse)" >&2; exit 1; }

PY=python3
python3 -c "import numpy, scipy" 2>/dev/null || PY="${XDG_CACHE_HOME:-$HOME/.cache}/stee-venv/bin/python"
[[ -x "$PY" ]] || command -v "$PY" >/dev/null 2>&1 || \
    { echo "numpy/scipy unavailable - run generate-presets.sh once to build the venv" >&2; exit 1; }

WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT

# ── Locate the hardware sink and the filter chain ────────────────────────────

SINK=$(pactl list short sinks | awk '{print $2}' | grep -E '__Speaker__sink$' | head -1 || true)
[[ -n "$SINK" ]] || SINK=$(pactl get-default-sink)
MON="${SINK}:monitor_FL"

# The chain's capture sink, found by the property that defines it rather than by
# name, so it is found whichever preset was deployed.
FILTER_ID=""; FILTER_NAME=""
read -r FILTER_ID FILTER_NAME <<<"$(pw-dump 2>/dev/null | python3 -c '
import json, sys
try:
    objs = json.load(sys.stdin)
except Exception:
    objs = []
for o in objs:
    if o.get("type") != "PipeWire:Interface:Node":
        continue
    p = o.get("info", {}).get("props", {})
    if p.get("media.class") == "Audio/Sink" and p.get("filter.smart"):
        print(o["id"], p.get("node.name", "?"))
        break
')" || true

if [[ "$BACKEND" == "auto" ]]; then
    if [[ -n "$FILTER_ID" ]]; then BACKEND="pipewire"; else BACKEND="easyeffects"; fi
fi
if [[ "$BACKEND" == "pipewire" && -z "$FILTER_ID" ]]; then
    echo "ERROR: no PipeWire filter-chain sink is loaded (looked for a smart filter sink)." >&2
    echo "       Install it with scripts/install-pipewire-chain.sh, or use --backend easyeffects." >&2
    exit 1
fi

# Sink volume, in dB - every monitor capture is attenuated by it.
VOL_RAW=$(LC_ALL=C pactl get-sink-volume "$SINK" 2>/dev/null || true)
VOL_DB=$(sed -n 's/.*front-left:[^/]*\/[^/]*\/ *\(-\?[0-9.]*\) dB.*/\1/p' <<<"$VOL_RAW" | head -1 || true)
[[ -n "$VOL_DB" ]] || { VOL_DB=0; echo "WARNING: could not read the sink volume in dB; assuming 0 dB" >&2; }

echo "Backend:    $BACKEND"
echo "Sink:       $SINK  (volume ${VOL_DB} dB)"
[[ "$BACKEND" == "pipewire" ]] && echo "Chain:      $FILTER_NAME (node $FILTER_ID)"

# The chain's own playback stream is always listed as a sink input; anything
# beyond it is another application and would contaminate the capture.
STREAMS=$(pactl list sink-inputs 2>/dev/null | grep -c 'Sink Input' || true)
EXPECTED=0; [[ "$BACKEND" == "pipewire" ]] && EXPECTED=1
[[ "${STREAMS:-0}" -le "$EXPECTED" ]] || \
    echo "WARNING: other audio streams are active; stop them or the numbers are meaningless." >&2

# ── Test signals ─────────────────────────────────────────────────────────────

"$PY" - "$WORK" "$LEVEL" "${TONE:-0}" <<'PY'
import sys
import numpy as np
from scipy.io import wavfile
work, level, tone = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
sr = 48000

rng = np.random.default_rng(42)
n = sr * 6
w = np.fft.rfft(rng.standard_normal(n))
f = np.fft.rfftfreq(n, 1 / sr)
shape = np.ones_like(f); shape[1:] = 1 / np.sqrt(f[1:]); shape[0] = 0
p = np.fft.irfft(w * shape, n)
p /= np.sqrt((p ** 2).mean())
p *= 10 ** (level / 20.0)
p = np.clip(p, -1, 1).astype(np.float32)
wavfile.write(f"{work}/pink.wav", sr, np.stack([p, p], 1))

if tone > 0:
    t = np.arange(sr * 5) / sr
    x = (10 ** (level / 20.0)) * np.sin(2 * np.pi * tone * t)
    env = np.minimum(1, np.minimum(t / 0.05, (t[-1] - t) / 0.05))
    x = (x * env).astype(np.float32)
    wavfile.write(f"{work}/tone.wav", sr, np.stack([x, x], 1))
PY

# ── PipeWire filter-chain backend ────────────────────────────────────────────

capture_pw() {   # capture_pw <signal-wav> <in-wav> <out-wav>
    # Two taps, one pass: the chain's input sink (pre-DSP) and the hardware
    # sink's monitor (post-DSP, post-volume). pw-record must target the chain
    # by node id - targeting it by name silently falls back to the default
    # source, which yields two identical captures and a nonsense result.
    timeout 11 pw-record --format f32 --rate 48000 --target "$MON" "$3" >/dev/null 2>&1 &
    local rec_out=$!
    timeout 11 pw-record --format f32 --rate 48000 --target "$FILTER_ID" "$2" >/dev/null 2>&1 &
    local rec_in=$!
    sleep 1
    timeout 12 pw-play --target "$SINK" "$1" >/dev/null 2>&1 || true
    sleep 0.3
    kill "$rec_out" "$rec_in" 2>/dev/null || true
    wait "$rec_out" "$rec_in" 2>/dev/null || true

    if cmp -s "$2" "$3"; then
        echo "ERROR: the two captures are identical - the input tap did not attach." >&2
        echo "       Check that node $FILTER_ID still exists (pw-cli ls Node)." >&2
        exit 1
    fi
}

if [[ "$BACKEND" == "pipewire" ]]; then
    echo "  measuring pink noise ..."
    capture_pw "$WORK/pink.wav" "$WORK/pink_in.wav" "$WORK/pink_out.wav"
    if [[ -n "$TONE" ]]; then
        echo "  measuring ${TONE} Hz tone ..."
        capture_pw "$WORK/tone.wav" "$WORK/tone_in.wav" "$WORK/tone_out.wav"
    fi

    "$PY" - "$WORK" "$VOL_DB" "${TONE:-0}" <<'PY'
import os
import sys
import warnings
import numpy as np
from scipy.io import wavfile

# pw-record writes chunks scipy does not recognise; harmless.
warnings.filterwarnings("ignore", category=wavfile.WavFileWarning)

work, vol_db, tone = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])

def load(path):
    r, d = wavfile.read(path)
    d = d.astype(np.float64)
    if d.ndim > 1:
        d = d[:, 0]
    if np.abs(d).max() > 1.5:
        d /= 32768.0
    return r, d[int(1.5 * r):int(4.5 * r)]

sr, a_in = load(f"{work}/pink_in.wav")
_,  a_out = load(f"{work}/pink_out.wav")

def db(x):
    return 20 * np.log10(np.sqrt((x ** 2).mean()) + 1e-12)

rms_in, rms_out = db(a_in), db(a_out)
peak_out = 20 * np.log10(np.abs(a_out).max() + 1e-12) - vol_db

print()
print("Pink noise through the chain")
print("-" * 56)
print(f"  chain input  (pre-DSP tap)      {rms_in:8.2f} dBFS")
print(f"  chain output (sink monitor)     {rms_out:8.2f} dBFS")
print(f"  sink volume                     {vol_db:8.2f} dB")
print(f"  DSP gain, volume-compensated    {rms_out - rms_in - vol_db:+8.2f} dB")
print(f"  peak at the sink, pre-volume    {peak_out:8.2f} dBFS  (limiter: -1.0)")
print()
print("  A DSP gain near 0 dB together with a flat response below means the")
print("  chain is loaded but not processing. The shipped Game-Warm chain")
print("  measures about +3 dB, and its response is anything but flat.")

# Third-octave transfer function: output relative to input, so the test signal
# spectrum cancels out and what is left is the chain itself.
def bands(sig):
    n = 1 << 15
    usable = len(sig) // n * n
    seg = sig[:usable].reshape(-1, n)
    P = (np.abs(np.fft.rfft(seg * np.hanning(n), axis=1)) ** 2).mean(0)
    f = np.fft.rfftfreq(n, 1 / sr)
    out, fc = {}, 31.25
    while fc < 16000:
        m = (f >= fc / 2 ** (1 / 6)) & (f < fc * 2 ** (1 / 6))
        out[fc] = 10 * np.log10(P[m].sum() + 1e-30)
        fc *= 2 ** (1 / 3)
    return out

bi, bo = bands(a_in), bands(a_out)
ref = min(bi, key=lambda x: abs(x - 1000))
norm = bo[ref] - bi[ref]
print()
print("Chain response, third-octave, normalised at 1 kHz")
print("-" * 56)
for fc in bi:
    v = bo[fc] - bi[fc] - norm
    bar = ("+" if v >= 0 else "-") * min(int(abs(v)), 24)
    print(f"  {fc:7.0f} Hz {v:+7.1f} dB  {bar}")

if tone > 0 and os.path.exists(f"{work}/tone_out.wav"):
    print()
    print(f"THD+N at {tone:.0f} Hz")
    print("-" * 56)
    print("  the input row is a clean digital reference, NOT a floor for the")
    print("  output row: it never traverses the hardware sink's capture path,")
    print("  which is where this machine's ~6-10 % floor comes from. Read the")
    print("  output row as an upper bound, not as the chain's distortion.")
    for tag, label in (("in", "chain input "), ("out", "chain output")):
        r, a = load(f"{work}/tone_{tag}.wav")
        n = len(a)
        A = np.abs(np.fft.rfft(a * np.hanning(n)))
        f = np.fft.rfftfreq(n, 1 / r)
        def amp(f0, bw=8):
            m = (f > f0 - bw) & (f < f0 + bw)
            return np.sqrt((A[m] ** 2).sum())
        fund = amp(tone)
        har = np.sqrt(sum(amp(tone * k) ** 2 for k in range(2, 9)))
        lvl = 20 * np.log10(fund / (n / 2) + 1e-12)
        print(f"  {label}  {lvl:8.2f} dB fundamental   {100 * har / fund:7.3f} %")
PY
    exit 0
fi

# ── EasyEffects backend ──────────────────────────────────────────────────────

command -v easyeffects >/dev/null || { echo "easyeffects not found, and no filter-chain is loaded" >&2; exit 1; }
pgrep -x easyeffects >/dev/null || echo "WARNING: easyeffects does not appear to be running" >&2

capture_ee() {   # capture_ee <preset> <signal-wav> <out-wav>
    timeout 10 easyeffects -l "$1" >/dev/null 2>&1 || true
    sleep 2
    timeout 9 pw-record --format f32 --rate 48000 --target "$MON" "$3" >/dev/null 2>&1 &
    local rec=$!
    sleep 0.5
    timeout 12 pw-play --target easyeffects_sink "$2" >/dev/null 2>&1 || true
    sleep 0.3
    kill "$rec" 2>/dev/null || true
    wait "$rec" 2>/dev/null || true
}

# The bypass preset is always measured first so every number has a reference.
ALL="$BYPASS"
for p in $PRESETS; do [[ "$p" == "$BYPASS" ]] || ALL="$ALL $p"; done

for p in $ALL; do
    echo "  measuring $p ..."
    capture_ee "$p" "$WORK/pink.wav" "$WORK/pink_$p.wav"
    [[ -n "$TONE" ]] && capture_ee "$p" "$WORK/tone.wav" "$WORK/tone_$p.wav"
done

"$PY" - "$WORK" "$TONE" $ALL <<'PY'
import sys, os
import warnings
import numpy as np
from scipy.io import wavfile

warnings.filterwarnings("ignore", module="scipy")

work = sys.argv[1]
tone = float(sys.argv[2] or 0)
presets = sys.argv[3:]

def load(path):
    r, d = wavfile.read(path)
    d = d.astype(np.float64)
    if d.ndim > 1:
        d = d[:, 0]
    if np.abs(d).max() > 1.5:
        d /= 32768.0
    return r, d

print()
print(f"{'preset':28s} {'RMS dBFS':>9s} {'vs first':>9s}")
print("-" * 50)
ref = None
for p in presets:
    r, d = load(f"{work}/pink_{p}.wav")
    a = d[int(1.0 * r):int(4.5 * r)]
    rms = 20 * np.log10(np.sqrt((a ** 2).mean()) + 1e-12)
    if ref is None:
        ref = rms
    print(f"{p:28s} {rms:9.2f} {rms - ref:+9.2f}")
print()
print("Every row shares one sink volume setting, so the differences hold even")
print("though the absolute levels are attenuated by it.")

if tone > 0:
    print()
    print(f"{'preset':28s} {'fundamental':>12s} {'THD+N':>8s}")
    print("-" * 50)
    print("(first row is the bypass reference = the measurement floor;")
    print(" differences smaller than it are not meaningful)")
    for p in presets:
        path = f"{work}/tone_{p}.wav"
        if not os.path.exists(path):
            continue
        r, d = load(path)
        a = d[int(1.2 * r):int(4.0 * r)]
        n = len(a)
        A = np.abs(np.fft.rfft(a * np.hanning(n)))
        f = np.fft.rfftfreq(n, 1 / r)
        def amp(f0, bw=8):
            m = (f > f0 - bw) & (f < f0 + bw)
            return np.sqrt((A[m] ** 2).sum())
        fund = amp(tone)
        har = np.sqrt(sum(amp(tone * k) ** 2 for k in range(2, 9)))
        db = 20 * np.log10(fund / (n / 2) + 1e-12)
        print(f"{p:28s} {db:11.2f}dB {100 * har / fund:7.3f}%")
PY

echo ""
echo "Reload your normal preset when done:  easyeffects -l Dolby-Game-Warm"
