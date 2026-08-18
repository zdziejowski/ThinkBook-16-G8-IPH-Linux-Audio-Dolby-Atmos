#!/usr/bin/env bash
# generate-presets.sh
#
# Generate EasyEffects presets from a Lenovo Dolby DAX3 tuning XML.
#
# WHAT WAS FIXED vs the upstream script (mister2d/thinkpad-linux-audio)
# --------------------------------------------------------------------
#  1. DAX3 directory discovery. Upstream hardcodes  Dolby/dax3/ext_thinkpad/ .
#     Current Lenovo packages use  Dolby/ext_lenovo_AIO_rtk_<ver>/  (and other
#     names). This script searches for ANY directory containing DEV_*_SUBSYS_*.xml
#     files, so it keeps working when Lenovo renames the folder again.
#
#  2. Hardware ID. Upstream matches on the PCI subsystem ID. The tuning is
#     actually selected by the HDA CODEC subsystem ID. This script takes the
#     codec ID (--codec-subsys) and auto-detects it when not supplied.
#
#  3. numpy/scipy. On Arch and other distros with an externally-managed Python,
#     `pip install` into the system interpreter fails. This script builds a
#     throwaway venv instead.
#
#  4. --volmax-slot output-gain is passed by default. See README.md: on the
#     ThinkBook 16 G8+ it is about +3 dB louder than the converter's default
#     slot. It is a loudness-first trade with an unquantified distortion cost -
#     the distortion could not be measured here, because the capture path's own
#     THD floor swamps it. Override with --volmax-slot input-gain.
#
#  5. The converter checkout is pinned to a revision, so re-running this script
#     later reproduces the same IRS bytes instead of silently picking up
#     upstream changes. Override with --converter-rev.
#
# Usage:
#   bash generate-presets.sh [OPTIONS]
#
# Options:
#   --driver-exe PATH     Lenovo audio driver installer (.exe), extracted with innoextract
#   --driver-dir PATH     Already-extracted driver directory (use instead of --driver-exe)
#   --codec-subsys ID     8-hex-digit codec subsystem ID, e.g. 17AA3940.
#                         Omit to auto-detect from /proc/asound.
#   --output-dir PATH     Where to write presets/ and irs/   (default: ./generated/<ID>)
#   --volmax-slot SLOT    output-gain (default) | input-gain
#   --profile NAME        Generate only one profile (default: all)
#   --install             Also copy into the EasyEffects data directory
#   --autoload PRESET     Set EasyEffects autoload to PRESET (implies --install)
#   --converter-rev REV   Converter revision to check out (default: the pinned
#                         revision the shipped assets were built with).
#                         Pass HEAD to follow upstream instead.
#   --help                Show this help

set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

DRIVER_EXE=""; DRIVER_DIR=""; CODEC_SUBSYS=""; OUTPUT_DIR=""
VOLMAX_SLOT="output-gain"; PROFILE=""; INSTALL=0; AUTOLOAD=""
EE_DATA="${HOME}/.local/share/easyeffects"

# The revision the assets in this package were generated with. Upstream keeps
# changing the DSP; a floating checkout would produce different IRS bytes and
# make SHA256SUMS fail for reasons that look like corruption.
CONVERTER_REV="794eb77"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --driver-exe)   DRIVER_EXE="$2"; shift 2 ;;
        --driver-dir)   DRIVER_DIR="$2"; shift 2 ;;
        --codec-subsys) CODEC_SUBSYS="${2^^}"; shift 2 ;;
        --output-dir)   OUTPUT_DIR="$2"; shift 2 ;;
        --volmax-slot)  VOLMAX_SLOT="$2"; shift 2 ;;
        --profile)      PROFILE="$2"; shift 2 ;;
        --install)      INSTALL=1; shift ;;
        --autoload)     AUTOLOAD="$2"; INSTALL=1; shift 2 ;;
        --ee-data)      EE_DATA="$2"; shift 2 ;;
        --converter-rev) CONVERTER_REV="$2"; shift 2 ;;
        --help|-h)      sed -n '/^# Usage:/,/^set -e/{ /^#/{ s/^# \{0,1\}//; p } }' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

command -v python3 >/dev/null || die "python3 not found"
command -v git     >/dev/null || die "git not found"

# ── 1. Auto-detect the codec subsystem ID ────────────────────────────────────

CODEC_DEV=""      # e.g. 0287, from the codec vendor id 0x10ec0287
PCI_TOKEN=""      # e.g. 388817AA, from the HDA controller's PCI subsystem

for c in /proc/asound/card*/codec#*; do
    [[ -r "$c" ]] || continue
    grep -qiE '^Codec:.*(HDMI|DisplayPort)' "$c" && continue
    vid=$(grep -m1 '^Vendor Id:'    "$c" | sed 's/^Vendor Id: *//')    || continue
    sid=$(grep -m1 '^Subsystem Id:' "$c" | sed 's/^Subsystem Id: *//') || continue
    [[ -n "${vid:-}" && -n "${sid:-}" ]] || continue
    CODEC_DEV=$(printf '%04X' $(( vid & 0xFFFF )))
    [[ -n "$CODEC_SUBSYS" ]] || CODEC_SUBSYS=$(printf '%08X' "$((sid))")
    break
done

for dev in /sys/bus/pci/devices/*; do
    [[ -r "$dev/class" && -r "$dev/subsystem_vendor" ]] || continue
    case "$(cat "$dev/class")" in 0x0403*|0x0401*|0x040300|0x040100) ;; *) continue ;; esac
    sv=$(cat "$dev/subsystem_vendor"); sd=$(cat "$dev/subsystem_device")
    PCI_TOKEN="$(printf '%04X' "$((sd))")$(printf '%04X' "$((sv))")"
    break
done

[[ -n "$CODEC_SUBSYS" ]] || die "Could not detect codec subsystem ID. Pass --codec-subsys (run identify-hardware.sh)."
[[ "$CODEC_SUBSYS" =~ ^[0-9A-F]{8}$ ]] || die "--codec-subsys must be 8 hex digits, e.g. 17AA3940 (got: $CODEC_SUBSYS)"
info "Codec DEV_${CODEC_DEV:-????}, SUBSYS_${CODEC_SUBSYS}, PCI_SUBSYS_${PCI_TOKEN:-????????}"

# ── 2. Extract the driver if needed ──────────────────────────────────────────

if [[ -n "$DRIVER_EXE" ]]; then
    command -v innoextract >/dev/null || die "innoextract not found (pacman -S innoextract)"
    DRIVER_DIR="$(mktemp -d)"
    # An extracted Lenovo audio driver is hundreds of MB; do not leave it behind.
    trap 'rm -rf "$DRIVER_DIR"' EXIT
    info "Extracting $DRIVER_EXE to a temporary directory ..."
    innoextract -e "$DRIVER_EXE" -d "$DRIVER_DIR"
fi
[[ -n "$DRIVER_DIR" ]] || die "Provide --driver-exe or --driver-dir."
[[ -d "$DRIVER_DIR" ]] || die "Not a directory: $DRIVER_DIR"

# ── 3. Locate the tuning XML (folder-name agnostic) ──────────────────────────

# A codec subsystem ID is NOT unique on its own. In the 11.223.258.40 package,
# SUBSYS_17AA3940 appears three times: once under DEV_0257 and twice under
# DEV_0287 with different PCI_SUBSYS tokens. Match the full triple first, then
# relax one constraint at a time so the script still works when a field is
# unknown - but never silently accept a different codec.
# awk NR==1 rather than head -1: head exits after the first line, and the
# SIGPIPE that follows makes the pipeline fail under `set -o pipefail`.
find_xml() { find "$DRIVER_DIR" -type f -name "$1" ! -name "*_settings.xml" 2>/dev/null | sort | awk 'NR==1'; }

XML_FILE=""
if [[ -n "$CODEC_DEV" && -n "$PCI_TOKEN" ]]; then
    XML_FILE=$(find_xml "DEV_${CODEC_DEV}_SUBSYS_${CODEC_SUBSYS}_PCI_SUBSYS_${PCI_TOKEN}.xml")
fi
if [[ -z "$XML_FILE" && -n "$CODEC_DEV" ]]; then
    XML_FILE=$(find_xml "DEV_${CODEC_DEV}_SUBSYS_${CODEC_SUBSYS}_*.xml")
    [[ -n "$XML_FILE" ]] && echo "WARNING: no exact PCI_SUBSYS_${PCI_TOKEN} match; using $(basename "$XML_FILE")" >&2
fi
if [[ -z "$XML_FILE" ]]; then
    matches=$(find "$DRIVER_DIR" -type f -name "DEV_*_SUBSYS_${CODEC_SUBSYS}_*.xml" ! -name "*_settings.xml" 2>/dev/null | sort)
    count=$(grep -c . <<<"${matches:-}" || true)
    if [[ "${count:-0}" -gt 1 ]]; then
        echo "Ambiguous: ${count} XMLs share SUBSYS_${CODEC_SUBSYS} across different codecs:" >&2
        sed 's|.*/|  |' <<<"$matches" >&2
        die "Pass the correct file explicitly, or re-run once identify-hardware.sh reports your codec DEV id."
    fi
    XML_FILE="${matches%%$'\n'*}"
fi

if [[ -z "$XML_FILE" ]]; then
    echo "No XML for codec subsystem ${CODEC_SUBSYS}. IDs present in this package:" >&2
    find "$DRIVER_DIR" -type f -name "DEV_*_SUBSYS_*.xml" ! -name "*_settings.xml" 2>/dev/null \
        | sed 's/.*_SUBSYS_\([0-9A-Fa-f]\{8\}\)_.*/  \1/' | sort -u >&2
    die "Codec subsystem ${CODEC_SUBSYS} not found."
fi
info "Tuning XML: $(basename "$XML_FILE")"

# ── 4. Converter + venv (numpy/scipy without touching the system Python) ─────

CACHE="${XDG_CACHE_HOME:-$HOME/.cache}/speaker-tuning-to-easyeffects"
if [[ ! -d "$CACHE/.git" ]]; then
    info "Cloning antoinecellerier/speaker-tuning-to-easyeffects ..."
    # Full clone: --depth=1 cannot check out a pinned revision.
    git clone https://github.com/antoinecellerier/speaker-tuning-to-easyeffects.git "$CACHE"
else
    info "Using cached converter: $CACHE"
fi

if [[ "$CONVERTER_REV" == "HEAD" ]]; then
    info "Converter revision: following upstream HEAD (output may differ from SHA256SUMS)"
else
    git -C "$CACHE" fetch --quiet origin || true
    git -C "$CACHE" checkout --quiet "$CONVERTER_REV" \
        || die "Converter revision '$CONVERTER_REV' not found in $CACHE"
    info "Converter revision: $(git -C "$CACHE" rev-parse --short HEAD) (pinned)"
fi
CONVERTER="$CACHE/dolby_to_easyeffects.py"
[[ -f "$CONVERTER" ]] || die "Converter not found at $CONVERTER"

PY=python3
if ! python3 -c "import numpy, scipy" 2>/dev/null; then
    VENV="${XDG_CACHE_HOME:-$HOME/.cache}/stee-venv"
    if [[ ! -x "$VENV/bin/python" ]]; then
        info "numpy/scipy missing - building venv at $VENV ..."
        python3 -m venv "$VENV"
        "$VENV/bin/pip" -q install --upgrade pip
        "$VENV/bin/pip" -q install numpy scipy
    fi
    PY="$VENV/bin/python"
fi

# ── 5. Generate ──────────────────────────────────────────────────────────────

[[ -n "$OUTPUT_DIR" ]] || OUTPUT_DIR="$(pwd)/generated/${CODEC_SUBSYS}"
mkdir -p "$OUTPUT_DIR/presets" "$OUTPUT_DIR/irs"

ARGS=(--endpoint internal_speaker --volmax-slot "$VOLMAX_SLOT"
      --output-dir "$OUTPUT_DIR/presets" --irs-dir "$OUTPUT_DIR/irs")
if [[ -n "$PROFILE" ]]; then ARGS+=(--profile "$PROFILE"); else ARGS+=(--all-profiles); fi

info "Generating (volmax slot: $VOLMAX_SLOT) -> $OUTPUT_DIR"
"$PY" "$CONVERTER" "${ARGS[@]}" "$XML_FILE"

info "Generated $(ls "$OUTPUT_DIR"/presets/*.json 2>/dev/null | wc -l) presets, $(ls "$OUTPUT_DIR"/irs/*.irs 2>/dev/null | wc -l) IRS files"

# ── 6. Install ───────────────────────────────────────────────────────────────

if [[ "$INSTALL" -eq 1 ]]; then
    # Flatpak installs use a different data dir; detect it.
    if [[ ! -d "$EE_DATA" && -d "$HOME/.var/app/com.github.wwmm.easyeffects/data/easyeffects" ]]; then
        EE_DATA="$HOME/.var/app/com.github.wwmm.easyeffects/data/easyeffects"
        info "Using Flatpak data dir: $EE_DATA"
    fi
    mkdir -p "$EE_DATA/irs" "$EE_DATA/output"
    cp "$OUTPUT_DIR"/irs/*.irs      "$EE_DATA/irs/"
    cp "$OUTPUT_DIR"/presets/*.json "$EE_DATA/output/"
    info "Installed to $EE_DATA"

    if [[ -n "$AUTOLOAD" ]]; then
        # Let the converter write the autoload binding - it resolves the
        # speaker sink's node name and device profile itself.
        "$PY" "$CONVERTER" "${ARGS[@]}" \
            --output-dir "$EE_DATA/output" --irs-dir "$EE_DATA/irs" \
            --autoload "$AUTOLOAD" "$XML_FILE" >/dev/null
        info "Autoload set to: $AUTOLOAD"
    fi
fi

echo ""
info "Done. If EasyEffects is running:  easyeffects -l <preset-name>"
