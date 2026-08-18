#!/usr/bin/env bash
# install-pipewire-chain.sh
#
# Install the pre-generated native PipeWire filter-chain - the deployed setup.
# Needs no driver package, no Python, no network and no converter checkout: the
# conf and the impulse response are both in this directory.
#
# Two things in the shipped conf are machine-specific and are rewritten here:
#   * the absolute path to the .irs file
#   * the node.name of the speaker sink the chain pins itself to, which encodes
#     the PCI address of the HDA controller
#
# Usage:
#   bash install-pipewire-chain.sh [--preset NAME] [--assets DIR]
#                                  [--sink NODE_NAME] [--no-restart] [--uninstall]
#
# Options:
#   --preset NAME    Preset to deploy (default: Dolby-Game-Warm). Only presets
#                    with a conf under <assets>/pipewire/ can be installed this
#                    way; for the others, regenerate with ee_to_pipewire.py.
#   --assets DIR     Asset directory containing pipewire/ and irs/
#                    (default: ../17AA3940 relative to this script)
#   --sink NODE      Pin to this sink node.name instead of auto-detecting
#   --no-restart     Write the files but do not restart PipeWire
#   --uninstall      Remove the chain and restart PipeWire
#
# EasyEffects and the chain must not both process the same audio. If an
# EasyEffects autostart entry is found, this script points it out.

set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARNING: $*" >&2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ASSETS="$HERE/../17AA3940"
PRESET="Dolby-Game-Warm"
SINK=""
RESTART=1
UNINSTALL=0
CONF_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/pipewire/pipewire.conf.d"

need_arg() { [[ $# -ge 2 && -n "${2:-}" ]] || die "$1 needs a value"; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        --preset)     need_arg "$@"; PRESET="$2"; shift 2 ;;
        --assets)     need_arg "$@"; ASSETS="$2"; shift 2 ;;
        --sink)       need_arg "$@"; SINK="$2";   shift 2 ;;
        --no-restart) RESTART=0;   shift ;;
        --uninstall)  UNINSTALL=1; shift ;;
        --help|-h)    sed -n '/^# Usage:/,/^set -e/{ /^#/{ s/^# \{0,1\}//; p } }' "$0"; exit 0 ;;
        *) die "Unknown option: $1" ;;
    esac
done

# The preset name becomes part of the paths this script writes to and removes,
# so keep it to characters that cannot escape the directory.
[[ "$PRESET" =~ ^[A-Za-z0-9._-]+$ ]] || die "Invalid preset name: $PRESET"

# The conf uses underscores where the preset name uses dashes, because the name
# also becomes a node name.
NODE_BASE="${PRESET//-/_}"
DST_CONF="$CONF_DIR/${NODE_BASE}.conf"
DST_IRS="$CONF_DIR/${NODE_BASE}.irs"

restart_pipewire() {
    if [[ "$RESTART" -eq 1 ]]; then
        info "Restarting PipeWire ..."
        systemctl --user restart pipewire pipewire-pulse
        sleep 2
    else
        echo "    Not restarting. Apply with: systemctl --user restart pipewire pipewire-pulse"
    fi
}

if [[ "$UNINSTALL" -eq 1 ]]; then
    if [[ -f "$DST_CONF" || -f "$DST_IRS" ]]; then
        rm -f "$DST_CONF" "$DST_IRS"
        info "Removed $DST_CONF"
    else
        info "Nothing to remove at $DST_CONF"
    fi
    restart_pipewire
    exit 0
fi

# ── Inputs ───────────────────────────────────────────────────────────────────

SRC_CONF="$ASSETS/pipewire/${NODE_BASE}.conf"
SRC_IRS="$ASSETS/irs/${PRESET}.irs"
[[ -f "$SRC_CONF" ]] || die "No filter-chain conf for ${PRESET} at: $SRC_CONF"
[[ -f "$SRC_IRS"  ]] || die "No impulse response at: $SRC_IRS"

# ── Dependencies ─────────────────────────────────────────────────────────────

command -v pw-cli >/dev/null || die "pw-cli not found - install pipewire and pipewire-audio"
command -v pactl  >/dev/null || die "pactl not found - install libpulse"

# The chain uses two LSP LV2 plugins. PipeWire's filter-chain loads LV2 through
# lilv, so both the plugin bundle and lilv have to be present. Checked without
# pipelines on purpose: under `set -o pipefail`, `... | grep -q` reports failure
# when grep exits early and SIGPIPEs the producer.
MISSING=()
FOUND_LV2=0
for d in /usr/lib/lv2 /usr/lib64/lv2 /usr/local/lib/lv2 ${LV2_PATH:+${LV2_PATH//:/ }} "$HOME/.lv2"; do
    [[ -d "$d/lsp-plugins.lv2" ]] && FOUND_LV2=1 || true
done
[[ "$FOUND_LV2" -eq 1 ]] || MISSING+=("lsp-plugins-lv2")

LDCACHE=$(ldconfig -p 2>/dev/null || true)
case "$LDCACHE" in
    *liblilv*) ;;
    *) MISSING+=("lilv") ;;
esac

if [[ ${#MISSING[@]} -gt 0 ]]; then
    die "Missing dependencies: ${MISSING[*]}
       Arch:          sudo pacman -S ${MISSING[*]}
       Debian/Ubuntu: sudo apt install lsp-plugins-lv2 liblilv-0-0"
fi

# ── Target sink ──────────────────────────────────────────────────────────────

if [[ -z "$SINK" ]]; then
    SINKS=$(pactl list short sinks || true)
    SINK=$(awk '{print $2}' <<<"$SINKS" | grep -E '__Speaker__sink$' | head -1 || true)
    [[ -n "$SINK" ]] || SINK=$(pactl get-default-sink)
fi
[[ -n "$SINK" ]] || die "Could not determine the speaker sink - pass --sink NODE_NAME"
case "$SINK" in
    *__Speaker__sink) ;;
    *) warn "Target sink '$SINK' does not look like an internal-speaker sink.
         The correction is only valid for the built-in speakers." ;;
esac

# ── Install ──────────────────────────────────────────────────────────────────

mkdir -p "$CONF_DIR"
cp "$SRC_IRS" "$DST_IRS"

# Escape what goes into a sed replacement: a path or node name containing & or a
# backslash would otherwise be interpreted rather than inserted.
sed_escape() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }
IRS_ESC=$(sed_escape "$DST_IRS")
SINK_ESC=$(sed_escape "$SINK")

# Substitute the two machine-specific values. The packaged conf carries
# placeholders; a conf freshly produced by ee_to_pipewire.py carries this
# machine's real values instead, and both forms are handled.
sed -e "s|filename = \"[^\"]*\"|filename = \"$IRS_ESC\"|g" \
    -e "s|node.name = \"@SPEAKER_SINK@\"|node.name = \"$SINK_ESC\"|g" \
    -e "s|node.name = \"alsa_output[^\"]*\"|node.name = \"$SINK_ESC\"|g" \
    "$SRC_CONF" > "$DST_CONF"

grep -qF "$DST_IRS" "$DST_CONF" || die "IRS path substitution failed in $DST_CONF"
grep -qF "$SINK"    "$DST_CONF" || die "Target sink substitution failed in $DST_CONF"
# Placeholders survive in the header comments on purpose; only live settings matter.
LEFTOVER=$(grep -v '^[[:space:]]*#' "$DST_CONF" | grep -c '@[A-Z_]*@' || true)
[[ "${LEFTOVER:-0}" -eq 0 ]] || die "Unsubstituted placeholder left in $DST_CONF"

info "Installed $DST_CONF"
info "  impulse response: $DST_IRS"
info "  pinned to sink:   $SINK"

# ── Do not let EasyEffects process the same audio ────────────────────────────

AUTOSTART="${XDG_CONFIG_HOME:-$HOME/.config}/autostart/easyeffects-service.desktop"
if [[ -f "$AUTOSTART" ]]; then
    warn "EasyEffects autostart is still enabled: $AUTOSTART
         Running both applies the correction twice. Remove it with:
           rm '$AUTOSTART' && easyeffects -q"
fi
pgrep -x easyeffects >/dev/null && warn "EasyEffects is running right now - quit it with: easyeffects -q"

restart_pipewire

# ── Verify ───────────────────────────────────────────────────────────────────

if [[ "$RESTART" -eq 1 ]]; then
    echo ""
    NODES=$(pw-cli ls Node 2>/dev/null || true)
    if [[ "$NODES" == *"effect_input.${NODE_BASE}"* ]]; then
        info "Chain is up: effect_input.${NODE_BASE}"
        LINKS=$(pw-link -lI 2>/dev/null || true)
        grep -A1 "effect_output.${NODE_BASE}" <<<"$LINKS" || true
        echo ""
        echo "  Default sink stays the hardware speaker sink - streams are routed"
        echo "  through the chain transparently. Measure it with:"
        echo "    bash '$HERE/measure-loudness.sh'"
    else
        die "Chain did not load. Look for the reason with:
       journalctl --user -u pipewire --since '1 min ago' | grep -i 'filter\|lv2\|error'"
    fi
fi
