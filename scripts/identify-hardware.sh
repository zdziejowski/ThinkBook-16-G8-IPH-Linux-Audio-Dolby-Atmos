#!/usr/bin/env bash
# identify-hardware.sh
#
# Identify the hardware IDs needed to pick the correct Dolby DAX3 tuning XML
# out of a Lenovo audio driver package.
#
# WHY THIS SCRIPT EXISTS
# ----------------------
# The upstream script (mister2d/thinkpad-linux-audio) reports the *PCI subsystem
# ID* of the HD Audio controller and tells you to use it. On modern Lenovo
# machines that is the wrong number: the DAX3 XML is selected by the *HDA codec
# subsystem ID*, which is a different value.
#
# On a ThinkBook 16 G8+ IPH, for example:
#   PCI subsystem ID    = 17AA:3888   <- appears in the filename, but as the
#                                        SECOND token (PCI_SUBSYS_388817AA)
#   codec subsystem ID  = 0x17AA3940  <- this is what selects the tuning
#
# The XML is named DEV_0287_SUBSYS_17AA3940_PCI_SUBSYS_388817AA.xml. Four
# different XMLs share PCI_SUBSYS_3888, one per SKU, and only the codec
# subsystem ID tells them apart.
#
# Usage: bash identify-hardware.sh

set -euo pipefail

echo "=== Machine ==="
for f in product_name product_version sys_vendor; do
    [[ -r "/sys/class/dmi/id/$f" ]] && printf "  %-16s %s\n" "$f:" "$(cat "/sys/class/dmi/id/$f")"
done
echo ""

echo "=== HDA codecs (THIS is the ID that selects the tuning XML) ==="
codec_found=0
for c in /proc/asound/card*/codec#*; do
    [[ -r "$c" ]] || continue
    name=$(grep -m1 '^Codec:' "$c" 2>/dev/null | sed 's/^Codec: *//') || true
    vid=$(grep -m1 '^Vendor Id:' "$c" 2>/dev/null | sed 's/^Vendor Id: *//') || true
    sid=$(grep -m1 '^Subsystem Id:' "$c" 2>/dev/null | sed 's/^Subsystem Id: *//') || true
    [[ -z "${sid:-}" ]] && continue

    # Skip HDMI/DisplayPort codecs - they are not the internal speaker path.
    case "${name:-}" in
        *HDMI*|*DisplayPort*) continue ;;
    esac

    # 0x10ec0287 -> DEV_0287 ; 0x17aa3940 -> SUBSYS_17AA3940
    # Guarded: a codec file that reports these in an unexpected format would
    # otherwise abort the whole report under `set -e`.
    [[ "$vid" =~ ^0x[0-9a-fA-F]+$ && "$sid" =~ ^0x[0-9a-fA-F]+$ ]] || continue
    dev=$(printf '%04X' $(( vid & 0xFFFF )) )
    subsys=$(printf '%08X' $(( sid )) )

    echo "  Codec:            ${name:-unknown}"
    echo "  Vendor Id:        ${vid}"
    echo "  Subsystem Id:     ${sid}"
    echo ""
    echo "  ==> Look for an XML named:  DEV_${dev}_SUBSYS_${subsys}_PCI_SUBSYS_*.xml"
    echo ""
    codec_found=1
done

if [[ "$codec_found" -eq 0 ]]; then
    echo "  No HDA codec found under /proc/asound/."
    echo "  If this machine uses SoundWire instead of HDA, check:"
    echo "    ls /sys/bus/soundwire/devices/"
    echo "  and look for SOUNDWIRE_MAN_*_FUNC_*_SUBSYS_*.xml in the driver package."
    echo ""
fi

echo "=== PCI audio subsystem (secondary token in the XML filename) ==="
for dev in /sys/bus/pci/devices/*; do
    [[ -r "$dev/class" && -r "$dev/subsystem_vendor" ]] || continue
    class=$(cat "$dev/class")
    subvendor=$(cat "$dev/subsystem_vendor")
    case "$class" in
        0x0403*|0x0401*|0x040300|0x040100) ;;
        *) continue ;;
    esac
    [[ "$subvendor" == "0x17aa" ]] || continue
    subdevice=$(cat "$dev/subsystem_device")
    pci_id=$(printf '%04X' "$((subdevice))")
    echo "  ${dev##*/}   subsystem 17AA:${pci_id}"
    echo "  ==> filename token: PCI_SUBSYS_${pci_id}17AA"
done
echo ""

echo "=== Internal speakers ==="
spk=$(grep -hoE '(Bass )?Speaker Playback (Switch|Volume)' /proc/asound/card*/codec#* 2>/dev/null | sort -u)
if [[ -n "$spk" ]]; then echo "$spk" | sed 's/^/  /'; else echo "  (none reported)"; fi
echo ""

echo "Next: bash generate-presets.sh --driver-dir <extracted-driver> --codec-subsys <SUBSYS from above>"
