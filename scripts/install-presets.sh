#!/usr/bin/env bash
# install-presets.sh
#
# Install the pre-generated presets into EasyEffects and (optionally) bind one
# to the speaker sink via autoload. Needs no driver package, no Python, and no
# network - use this after a system reinstall.
#
# Usage:
#   bash install-presets.sh [--autoload PRESET] [--assets DIR] [--ee-data DIR]
#
# Options:
#   --autoload PRESET   Bind PRESET to the internal-speaker sink (e.g. Dolby-Game-Warm)
#   --assets DIR        Asset directory containing presets/ and irs/
#                       (default: ../17AA3940 relative to this script)
#   --ee-data DIR       EasyEffects data dir (auto-detects native vs Flatpak)

set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASSETS="$HERE/../17AA3940"
AUTOLOAD=""
EE_DATA=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --autoload) AUTOLOAD="$2"; shift 2 ;;
        --assets)   ASSETS="$2";   shift 2 ;;
        --ee-data)  EE_DATA="$2";  shift 2 ;;
        --help|-h)  sed -n '/^# Usage:/,/^set -e/{ /^#/{ s/^# \{0,1\}//; p } }' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

[[ -d "$ASSETS/presets" && -d "$ASSETS/irs" ]] || die "No presets/ and irs/ under: $ASSETS"

# ── EasyEffects data directory ───────────────────────────────────────────────

if [[ -z "$EE_DATA" ]]; then
    NATIVE="$HOME/.local/share/easyeffects"
    FLATPAK="$HOME/.var/app/com.github.wwmm.easyeffects/data/easyeffects"
    if   [[ -d "$FLATPAK" && ! -d "$NATIVE" ]]; then EE_DATA="$FLATPAK"
    else EE_DATA="$NATIVE"; fi
fi
info "EasyEffects data dir: $EE_DATA"

mkdir -p "$EE_DATA/irs" "$EE_DATA/output"
cp "$ASSETS"/irs/*.irs      "$EE_DATA/irs/"
cp "$ASSETS"/presets/*.json "$EE_DATA/output/"
info "Installed $(ls "$ASSETS"/presets/*.json | wc -l) presets and $(ls "$ASSETS"/irs/*.irs | wc -l) impulse responses"

# ── Autoload binding ─────────────────────────────────────────────────────────

if [[ -n "$AUTOLOAD" ]]; then
    [[ -f "$EE_DATA/output/${AUTOLOAD}.json" ]] || die "No such preset: ${AUTOLOAD}.json"
    command -v pactl >/dev/null || die "pactl not found (install libpulse) - set autoload in the EasyEffects UI instead"

    # Find the internal-speaker sink. UCM names it *__Speaker__sink; older
    # non-UCM setups fall back to the default sink.
    SINK=$(pactl list short sinks | awk '{print $2}' | grep -E '__Speaker__sink$' | head -1 || true)
    [[ -n "$SINK" ]] || SINK=$(pactl get-default-sink)
    [[ -n "$SINK" ]] || die "Could not determine the speaker sink"

    # Use the sink's own Description (device description + profile), which is
    # what EasyEffects stores - not the device.description property, which omits
    # the profile suffix.
    DESC=$(pactl list sinks | awk -v s="$SINK" '
        /^\s*Name: /      { cur = $2 }
        /^\s*Description: / && cur == s { sub(/^[[:space:]]*Description:[[:space:]]*/,""); print; exit }')

    # The description is written into JSON below, and device descriptions do
    # contain quotes on some machines.
    DESC=${DESC//\\/\\\\}
    DESC=${DESC//\"/\\\"}

    # EasyEffects keys the binding on the device profile, which for UCM sinks is
    # the middle token of the node name: ...HiFi__Speaker__sink -> Speaker
    PROFILE=$(sed -n 's/.*__\([^_]*\)__sink$/\1/p' <<<"$SINK")
    [[ -n "$PROFILE" ]] || PROFILE="analog-stereo"

    mkdir -p "$EE_DATA/autoload/output"
    OUT="$EE_DATA/autoload/output/${SINK}:${PROFILE}.json"
    cat > "$OUT" <<EOF
{
    "device": "${SINK}",
    "device-description": "${DESC}",
    "device-profile": "${PROFILE}",
    "preset-name": "${AUTOLOAD}"
}
EOF
    info "Autoload: ${AUTOLOAD} -> ${SINK} (profile ${PROFILE})"
fi

echo ""
info "Done."
echo "  Apply now:        easyeffects -l ${AUTOLOAD:-Dolby-Game-Warm}"
echo "  Global bypass off: easyeffects -b 2"
echo "  Autostart:        Preferences > Background Service > Autostart on login"
