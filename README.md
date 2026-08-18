# Dolby Atmos (DAX3) speaker presets for EasyEffects - Lenovo ThinkBook 16 G8+ IPH

EasyEffects output presets that reconstruct Lenovo's factory Dolby DAX3 speaker
tuning on Linux, extracted from the official Windows audio driver.

Linux gets no speaker correction out of the box: PipeWire sends a flat signal to
laptop drivers that were designed around a correction filter. These presets apply
the FIR correction, parametric EQ, multiband compression and per-band limiting
that Lenovo's acoustic engineers derived for **this specific chassis**.

---

## Which machine is this for?

| | |
|---|---|
| **Model** | Lenovo ThinkBook 16 G8+ IPH |
| **Machine type** | 21VH |
| **Codec** | Realtek ALC287 - vendor `0x10EC0287` |
| **Codec subsystem ID** | **`0x17AA3940`** ← selects the tuning |
| **PCI subsystem** | `17AA:3888` (HD Audio controller) |
| **Speakers** | 4 - 2× woofer (`0x14`) + 2× tweeter (`0x17`), no smart amplifier |
| **Kernel driver** | `sof-audio-pci-intel-ptl` (Intel Panther Lake) |
| **Source XML** | `DEV_0287_SUBSYS_17AA3940_PCI_SUBSYS_388817AA.xml` |
| **Tuning version** | 16, dated 2026-02-14 |
| **Driver package** | Realtek `6.0.9920.1` / Dolby DAX3 ext `11.223.258.40` (DriverVer 2026-02-22) |

**Check yours before using these files:**

```bash
bash scripts/identify-hardware.sh
```

If it does not report codec subsystem `0x17aa3940`, these presets are not tuned
for your machine - regenerate from your own driver (see [Reproducing](#reproducing-from-the-driver)).
They will still *play*, but the correction curve will be wrong for your cabinet.

Generated and verified on EndeavourOS (Arch), kernel 7.1.4, PipeWire 1.6.8,
WirePlumber 0.5.15, EasyEffects 8.2.8, lsp-plugins-lv2 1.2.33.

**Two ways to run it.** A native **PipeWire filter-chain** (what is deployed
here - no host application, cannot be closed by accident) or **EasyEffects**
(GUI, live preset switching). Both are covered below; do not run both at once.

---

## Contents

```
17AA3940/presets/       27 EasyEffects output presets (9 profiles × 3 tone variants)
                        + Nothing.json, an empty chain for A/B against bypass
17AA3940/irs/           27 matching impulse responses (48 kHz, stereo, float32, 4096 taps)
17AA3940/pipewire/      the deployed native PipeWire filter-chain (Game-Warm),
                        ready to install without the converter
source/                 the Lenovo DAX3 tuning XML everything was generated from
SHA256SUMS              integrity manifest for the audio assets (XML, .irs,
                        presets, conf) - sha256sum -c SHA256SUMS
LICENSE                 MIT for the scripts and docs; vendor notice for the
                        tuning data, which it does not cover
scripts/
  identify-hardware.sh       report the IDs that select your tuning XML
  generate-presets.sh        regenerate from a driver package
  install-presets.sh         install presets into EasyEffects (+ autoload)
  install-pipewire-chain.sh  install the filter-chain - no driver, Python or network
  measure-loudness.sh        verify the deployed chain and reproduce the numbers below
```

**Profiles:** Music, Dynamic, Movie, Game, Voice, Voice_Onlinecourse, and three
`Personalize_User*` slots (blank personalisation slots in DAX3 - they carry no
distinct tuning here and can be ignored).

**Tone variants:** `Balanced` (Lenovo's neutral reference target), `Detailed`
(lifted upper mids and treble), `Warm` (pulled-back presence region).

Recommended starting point: **`Dolby-Game-Warm`**. It has the shortest chain -
convolver → autogain → regulator → limiter, with no dialog enhancer and no
stereo widening - so it is the least coloured of the set beyond the speaker
correction itself.

---

## Quick install - PipeWire filter-chain (the deployed setup)

```bash
sudo pacman -S lsp-plugins-lv2 lilv          # Debian/Ubuntu: lsp-plugins-lv2 liblilv-0-0
bash scripts/install-pipewire-chain.sh       # installs, restarts PipeWire, verifies
```

That copies `17AA3940/pipewire/Dolby_Game_Warm.conf` and its impulse response
into `~/.config/pipewire/pipewire.conf.d/`, substituting the two machine-specific
values the conf carries as placeholders - `@IRS_PATH@` (the absolute path of the
impulse response) and `@SPEAKER_SINK@` (the speaker sink's `node.name`, which
encodes the PCI address of the HDA controller). No driver package, no Python, no
network, no converter checkout. The DSP then lives inside PipeWire itself and
starts with the audio server.

Keep using the ordinary **Speaker** output afterwards - it stays the default and
is routed through the chain transparently. Check it with
`bash scripts/measure-loudness.sh`; see [Verifying](#verifying-that-the-chain-is-actually-working).

Only `Dolby-Game-Warm` ships as a ready-made chain. For another profile, either
use EasyEffects or regenerate the conf with the converter's `ee_to_pipewire.py`.

---

## Quick install - EasyEffects

```bash
EE=~/.local/share/easyeffects                      # Flatpak: ~/.var/app/com.github.wwmm.easyeffects/data/easyeffects
mkdir -p "$EE/irs" "$EE/output"
cp 17AA3940/irs/*.irs      "$EE/irs/"
cp 17AA3940/presets/*.json "$EE/output/"
```

Then in EasyEffects pick a `Dolby-*` preset under **Output**, or from a shell:

```bash
easyeffects -l Dolby-Game-Warm
```

### Apply automatically at login

Autoload binds a preset to the speaker sink, so it re-applies on boot and when
you unplug headphones:

```bash
bash scripts/generate-presets.sh \
  --driver-dir /path/to/extracted-driver \
  --autoload Dolby-Game-Warm
```

EasyEffects must actually be running for autoload to do anything. Enable
**Preferences → Background Service → Autostart on login**, or drop in:

```ini
# ~/.config/autostart/easyeffects-service.desktop
[Desktop Entry]
Type=Application
Name=Easy Effects
Exec=easyeffects --gapplication-service
Terminal=false
```

---

## Reproducing from the driver

No Windows install, VM, or microphone measurement is involved. Everything is
read out of Lenovo's driver package; the only transformation is format
conversion.

### 1. Identify your hardware

```bash
bash scripts/identify-hardware.sh
```

> **The trap that costs people the most time.** There are *two* different
> "subsystem IDs" on these machines and they are not interchangeable:
>
> - **PCI subsystem** of the HD Audio controller - here `17AA:3888`
> - **HDA codec subsystem** - here `0x17AA3940` ← **this one selects the tuning**
>
> The upstream `thinkpad-linux-audio` script reports the *PCI* ID and tells you
> to search for `SUBSYS_17AAxxxx` with it. On this machine that finds nothing,
> because `3888` appears in the filename as the *second* token
> (`PCI_SUBSYS_388817AA`), not the first.
>
> Worse, the codec subsystem alone is **not unique either**. In this driver
> package `SUBSYS_17AA3940` matches three different files:
>
> ```
> DEV_0257_SUBSYS_17AA3940_PCI_SUBSYS_381817AA.xml   ← ALC257, different machine
> DEV_0287_SUBSYS_17AA3940_PCI_SUBSYS_384D17AA.xml   ← ALC287, different chassis
> DEV_0287_SUBSYS_17AA3940_PCI_SUBSYS_388817AA.xml   ← correct one
> ```
>
> You need the full triple: codec **DEV** id + codec **SUBSYS** + **PCI_SUBSYS**.
> `scripts/generate-presets.sh` matches all three and refuses to guess when the
> result is ambiguous.

### 2. Get and extract the driver

Download the audio driver for your machine from Lenovo's support site (search
your machine type, e.g. 21VH, under *Drivers & Software → Audio*). It is an Inno
Setup installer, which `innoextract` unpacks on Linux without running any
Windows code:

```bash
sudo pacman -S innoextract          # Debian/Ubuntu: apt install innoextract
innoextract -e <driver>.exe -d ./extracted/
```

### 3. Find the tuning XML

Modern packages put the XMLs in `Dolby/ext_lenovo_AIO_rtk_<version>/`. Older
ThinkPad packages used `Dolby/dax3/ext_thinkpad/`. **Do not hardcode either** -
the folder gets renamed between releases. Search by content instead:

```bash
find ./extracted -name 'DEV_*_SUBSYS_*.xml' ! -name '*_settings.xml' | head
```

### 4. Generate

```bash
bash scripts/generate-presets.sh \
  --driver-dir ./extracted \
  --output-dir ./generated \
  --install --autoload Dolby-Game-Warm
```

The script auto-detects your codec IDs, clones the converter, builds a private
venv for numpy/scipy (needed on Arch, where the system Python is
externally-managed), and generates every profile.

Requirements: `python3`, `git`, `innoextract`, plus `numpy`/`scipy` - the script
provisions the last two itself if they are missing.

Output is deterministic: the same XML and converter revision always produce
byte-identical IRS files.

---

## Loudness: why these presets deviate from the converter's default

**Short version: they are generated with `--volmax-slot output-gain`, not the
converter's default `input-gain`. On this machine that is roughly +3 dB louder.
It is a deliberate trade: read the caveat at the end of this section.**

The FIR correction normalises to its peak, so it costs broadband level -
−5.6 dB pink-weighted for the Game/Warm curve. Dolby's `volmax-boost` (+6 dB)
is meant to pay that back. The question is where in the chain it is injected.

The converter's default puts it on the **regulator's input**, so the +6 dB is
tamed by the per-band limiter before it can reach the brickwall. That is the
right call on devices with permissive regulator thresholds. This machine's
regulator is not permissive - ratio **100:1** with per-band thresholds of
**−16…−9 dB**. Ordinary music sits above those thresholds, so the regulator
clamps the boost away and keeps clamping.

Measured on the speaker sink's monitor (digital capture, so this is DSP
behaviour, not room acoustics), 6 s of pink noise at −20 dBFS RMS, all rows at
one unchanged volume setting - a sink monitor is tapped *after* the volume
control, so absolute levels here are offset by it and only the differences
between rows carry meaning:

| Preset | RMS | vs. no DSP |
|---|---|---|
| `Nothing` (bypass reference) | −35.08 dBFS | - |
| Game-Warm, volmax on `input-gain` (converter default) | −39.86 dBFS | **−4.78 dB** |
| Game-Warm, volmax on `output-gain` (**shipped here**) | −36.40 dBFS | **−1.32 dB** |
| Game-Warm, `--disable regulator` | −40.09 dBFS | −5.01 dB |
| Game-Warm, `--disable regulator --disable mbc` | −40.51 dBFS | −5.43 dB |

Note that *disabling* stages makes it **quieter**, not louder - with the
regulator gone, `volmax` falls back onto the brickwall limiter's input and gets
eaten there instead. Reaching for `--disable` to chase loudness is the wrong
instinct.

Those rows were captured under EasyEffects, where switching to the `Nothing`
preset gives a genuine bypass to compare against. Under the filter-chain there
is no bypass - `filter.smart` intercepts streams that target the hardware sink
too - so the deployed chain is measured differently: against its own input tap,
with the sink volume compensated arithmetically. Measured that way it applies
**+3.0…+3.2 dB** of broadband gain to pink noise, with peaks landing a couple of
dB under the brickwall limiter's −1 dBFS ceiling. Same conclusion, different
reference point: with `output-gain`, the correction ends up *louder* than
untreated audio rather than several dB quieter.

`bash scripts/measure-loudness.sh` reproduces whichever of the two applies - it
detects the live backend. The loudness figures are stable: repeated runs agree
to within ~0.2 dB, and the `input-gain` → `output-gain` advantage came out
between +2.6 and +3.5 dB every time.

### The caveat: distortion could not be measured here

Upstream's default exists for a reason. Putting the boost after the regulator
means the +6 dB reaches the brickwall limiter untamed, which was reported to
distort loud bass ([issue #23]). That risk is real and this setup does not
disprove it.

It could not be resolved on this machine, and the honest reason is that the
measurement floor is too high. Playing a 234 Hz tone **straight to the hardware
sink, with no processing anywhere in the path**, and capturing the sink monitor
still measures ~6-10 % THD+N. That floor is a property of the capture path, and
it swamps the differences between presets. Readings drifted between sessions
(the bypass reference alone ranged from 2 % to 6 %), so no reliable ranking can
be extracted from them.

What the readings did show, consistently, is that `output-gain` passes ~6 dB
more level at 234 Hz and sits further above the bypass floor than `input-gain`
does. That is **consistent with** upstream's warning, not a refutation of it.

So treat the shipped configuration as a deliberate loudness-first choice with an
unquantified distortion cost, not as a free win:

- If you hear the low end breaking up, buzzing or hardening on bass-heavy
  material at high volume, regenerate with **`--volmax-slot input-gain`**. You
  lose about 3 dB and get upstream's conservative behaviour.
- If you never hear it, there is nothing to fix.

Anyone with a proper measurement setup (loopback into a null sink, or an
external interface) is very welcome to settle this properly.

**This is device-specific either way.** The regulator thresholds that make the
default slot so lossy here are particular to this tuning. If you regenerate for
another model, re-measure before changing the slot.

### If you still want more level

1. **Enable the Autogain stage** in EasyEffects - it ships configured but
   bypassed, because without Dolby's Windows-side content classifier it can pump
   on quiet→loud transitions. Raise its *Target* a few dB at increased
   saturation risk.
2. **Allow volume above 100 %** - KDE: volume applet → *Raise maximum volume*;
   any desktop: `wpctl set-volume @DEFAULT_AUDIO_SINK@ 1.25`. This is digital
   gain applied after the limiter, so large values will clip.

---

## The PipeWire filter-chain in detail

EasyEffects is not a settings panel - it *is* the plugin host. The convolver,
compressor and limiter live inside its process, so the correction applies only
while it runs, and quitting it returns the sound to untreated. An autostart entry
handles that by keeping it alive headless, but the dependency remains.

The filter-chain moves the same DSP inside PipeWire: it starts with the audio
server, has no window, and there is no application to accidentally close.
`scripts/install-pipewire-chain.sh` deploys the copy shipped here. To build one
for a different preset instead, use the converter's translator:

```bash
# Arch: the lilv CLI tools are in 'lilv-tools' (there is no 'lilv-utils' package)
sudo pacman -S lsp-plugins-lv2 lilv-tools

python3 ee_to_pipewire.py ~/.local/share/easyeffects/output/Dolby-Movie-Warm.json

# EasyEffects and the chain must not both run, or the correction is applied twice
rm -f ~/.config/autostart/easyeffects-service.desktop
easyeffects -q

systemctl --user restart pipewire pipewire-pulse
```

The conf and a copy of the impulse response land in
`~/.config/pipewire/pipewire.conf.d/`. It loads with PipeWire, so it survives
reboots with no autostart entry involved.

With the chain active, an application targeting the ordinary speaker output is
routed through it transparently:

```
app → effect_input.Dolby_Game_Warm → effect_output.Dolby_Game_Warm → Speaker__sink
```

**To undo:**

```bash
bash scripts/install-pipewire-chain.sh --uninstall
# then re-enable EasyEffects if you want it back (see "Apply automatically at login")
```

### Verifying that the chain is actually working

```bash
bash scripts/measure-loudness.sh
```

It finds the chain by its `filter.smart` property, plays pink noise, captures
the chain's input tap *and* the speaker sink's monitor in one pass, and prints
the DSP gain plus a third-octave response. Healthy output on this machine: about
**+3 dB** of gain, peaks a few dB below the limiter's −1 dBFS ceiling, and a
distinctly non-flat response - 12-25 dB of cut below ~400 Hz, ≈+5…+7 dB around
630-800 Hz, a dip near 2.5 kHz, and ≈+8…+10 dB at 8-10 kHz. A gain near 0 dB
with a flat response means the chain loaded but is not processing.

Manual spot checks, if you prefer:

```bash
pw-cli ls Node | grep Dolby_Game_Warm      # two nodes: effect_input / effect_output
pactl get-default-sink                      # should still be the hardware Speaker sink
pw-link -lI | grep -A1 'effect_output'      # should feed Speaker__sink:playback_*
```

Three traps worth knowing before measuring anything by hand:

- **A sink monitor is tapped after the volume control.** Every captured level is
  attenuated by the current volume (60 % = −13.31 dB here). Compare only at one
  volume setting, or compensate.
- **There is no bypass path to compare against.** `filter.smart` also intercepts
  streams that explicitly target the hardware sink, so `pw-play --target <hw
  sink>` is processed as well. That is why the script taps the chain's input
  instead of hunting for an unprocessed route - and it is also proof that
  *everything* going to the speakers is corrected, not just streams that happen
  to pick the chain's sink.
- **`pw-record --target` needs the chain's node *id*.** Passing its node name
  silently falls back to the default source, which produces two identical
  captures and a meaningless 0 dB result.

### What you give up

Worth weighing before switching - this is not strictly an upgrade:

- **Live preset switching.** With EasyEffects, `easyeffects -l Dolby-Movie-Warm`
  applies instantly. With the filter-chain, changing profile means regenerating
  the conf and restarting PipeWire. If you switch between Game / Movie / Voice
  often, this is a real downgrade.
- **The GUI.** No live A/B against bypass, no spectrum display, no tweaking a
  stage to taste and hearing it immediately.
- **An extra entry in the sound output picker.** The chain sink appears as
  *"Dolby-Game-Warm"* alongside *"…HD Audio Speaker"*. Keep using the normal
  Speaker entry - it stays the default and is routed through the chain anyway.
  Selecting the Dolby entry also works, but the volume slider then sits on the
  chain rather than the speaker. Upstream documents this as unavoidable on
  multi-port HDA laptops like this one - hiding the chain either breaks
  PulseAudio bridging or leaves a dead phantom entry in the picker.
- **Per-application handling.** EasyEffects' exclusion lists have no equivalent.

### What you do *not* give up

- **Nothing from this particular preset.** The one stage `ee_to_pipewire` does
  not translate on HDA is autogain - and `Dolby-Game-Warm` ships with autogain
  bypassed anyway, so the translated chain is equivalent.
- The convolver, regulator, limiter and all gain staging carry over, including
  the `--volmax-slot output-gain` loudness choice, because that is baked into
  the preset JSON the translator reads.

Neither option is wrong. Keep EasyEffects if you like switching profiles and
having the GUI; move to the filter-chain if you want it to be invisible
infrastructure that cannot be turned off by accident.

---

## What about Bluetooth, HDMI and wired headphones?

**Nothing is applied to them, and that is correct.** This tuning is a correction
curve measured for one specific speaker assembly in one specific chassis - it
compensates cabinet resonances, the bass rolloff of these particular drivers,
and the measured mismatch between the left and right capsules. On headphones it
would not be neutral-but-pointless, it would be actively wrong: a strong EQ
fixing problems the transducer does not have. Dolby treats these paths
separately too - the driver ships a distinct
`Headphone_Default_Generic_Default_Atmos3.10.xml`.

Both setups bind to the **speaker sink's node name**, not to "whatever the
default output is", so every other device is bypassed without any configuration:

| Output | Sink node | Processed? |
|---|---|---|
| Laptop speakers | `…HiFi__Speaker__sink` | **yes** |
| Bluetooth headphones | `bluez_output.*` | no |
| HDMI / DisplayPort | `…HiFi__HDMI1/2/3__sink` | no |
| 3.5 mm headphone jack | `…HiFi__Headphones__sink` | no |

The headphone jack is the one case worth checking on your own machine, because
a laptop that exposes the jack as a *port on the same sink* rather than a
separate sink would get the speaker correction applied to headphones. On this
ThinkBook it does not: the ALSA card carries two UCM profiles that swap when you
plug in, so the sink node changes identity.

```
HiFi (HDMI1, HDMI2, HDMI3, Mic1, Mic2, Speaker)      ← speakers
HiFi (HDMI1, HDMI2, HDMI3, Headphones, Mic1, Mic2)   ← headphones plugged in
```

Verify yours with `pactl list cards | grep -E 'Profile|Headphone'`.

Mechanism per setup:

- **PipeWire filter-chain** - `filter.smart.target` pins the chain to the
  speaker sink's `node.name`; other sinks never enter the graph.
- **EasyEffects** - the autoload entry is keyed to
  `…Speaker__sink:Speaker`. Other devices have no entry, so the configured
  fallback (`Nothing`) applies.

There is no reason to build an equivalent for Bluetooth or HDMI. Correction only
makes sense when you know the transducer: Bluetooth headphones apply their own
vendor DSP, and whatever is downstream of an HDMI port is unknowable.

---

## Reproducing this exact setup

Everything needed to rebuild the current state, byte for byte, is in this
directory. This matters after a system reinstall, and because Lenovo ships
revised tuning in later driver releases - regenerating from a *newer* driver
would silently give you different filters.

**Pinned inputs:**

| | |
|---|---|
| Source XML | `source/DEV_0287_SUBSYS_17AA3940_PCI_SUBSYS_388817AA.xml` (committed here - do not re-download unless you intend to change tuning) |
| Converter revision | `antoinecellerier/speaker-tuning-to-easyeffects` @ `794eb77` (2026-07-24) - `generate-presets.sh` checks this revision out, so a later upstream change cannot silently alter the output |
| Generation flags | `--all-profiles --endpoint internal_speaker --volmax-slot output-gain` |
| Built with | Python 3.14.6, numpy 2.5.1, scipy 1.18.0 (in the script's own venv) |
| Integrity | `sha256sum -c SHA256SUMS` |

The converter is deterministic: same XML + same revision + same flags yields
byte-identical IRS and JSON files.

### Packages needed on a fresh Arch install

| Purpose | Arch packages |
|---|---|
| Audio server (usually already present) | `pipewire` `pipewire-pulse` `pipewire-audio` `wireplumber` |
| `pactl`, `pw-play`, `pw-record` - used by the install and measurement scripts | `libpulse` (`pw-*` ship with `pipewire`) |
| The chain's two LV2 plugins, and lilv to load them | `lsp-plugins-lv2` `lilv` |
| Only to *regenerate* from a driver package | `git` `python` `innoextract`, plus `lilv-tools` for `ee_to_pipewire.py` |
| Only for the EasyEffects route | `easyeffects` |

Debian/Ubuntu equivalents: `pipewire-audio`, `wireplumber`, `pulseaudio-utils`,
`lsp-plugins-lv2`, `liblilv-0-0`, `lilv-utils`.

`install-pipewire-chain.sh` checks for the plugin bundle and lilv before
touching anything and names the missing package if either is absent.

**Full restore after a reinstall - PipeWire filter-chain (the deployed setup).**
Nothing here needs the driver, the converter checkout, Python or a network
connection - the chain, its impulse response and the rewrite of the two
machine-specific values all come out of this directory:

```bash
sudo pacman -S lsp-plugins-lv2 lilv

sha256sum -c SHA256SUMS                      # confirm the assets are intact first
bash scripts/install-pipewire-chain.sh       # installs, restarts PipeWire, verifies

# optional: measure it
bash scripts/measure-loudness.sh
```

If the machine's HDA controller ends up on a different PCI address, the speaker
sink's `node.name` changes with it - the installer re-detects it, which is
exactly why those two values are placeholders rather than baked in. Everything
else in the conf is what `ee_to_pipewire.py` produced, unedited.

Installing the EasyEffects presets as well is still worthwhile even if you run
the chain: they are what you would regenerate a different profile's conf from,
and they give you a GUI to A/B with.

**Alternative - EasyEffects instead:**

```bash
# 1. presets, impulse responses, autoload binding - no driver or Python needed
bash scripts/install-presets.sh --autoload Dolby-Game-Warm

# 2. global bypass off (this is what silences everything if left on)
easyeffects -b 2

# 3. keep it running headless across reboots
cat > ~/.config/autostart/easyeffects-service.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Easy Effects
Exec=easyeffects --gapplication-service
Terminal=false
EOF

# 4. verify
sha256sum -c SHA256SUMS
bash scripts/measure-loudness.sh
```

Do not run both - the correction would be applied twice.

**About loudness specifically.** The level is a property of the preset files,
not of any external setting: the +6 dB `volmax-boost` sits on
`multiband_compressor#1`'s `output-gain` inside every JSON. Reinstalling those
files restores it exactly. The two things that are *not* captured here, because
they live outside the presets, are your PipeWire sink volume (a normal volume
setting) and any "allow volume above 100 %" desktop option.

**Regenerating from scratch** (only if you want to change tuning or flags):

```bash
bash scripts/generate-presets.sh \
  --driver-dir /path/to/extracted-driver \
  --output-dir ./17AA3940 \
  --volmax-slot output-gain
sha256sum -c SHA256SUMS      # confirms you reproduced the same bits
```

---

## Troubleshooting

**No sound from applications, but volume-change beeps still work.**
This is the failure mode that cost the most time here, and it looks exactly like
a broken driver. EasyEffects captures application streams into its own sink; if
it is running with *global bypass* on and no preset loaded, it can fail to build
its output stage, and audio goes into `easyeffects_sink` and never comes out.
Desktop notification beeps keep working because `libcanberra` connects straight
to the hardware sink and is never captured - which is precisely what makes the
symptom so misleading.

Check whether the hardware sink has any input at all:

```bash
pw-link -l | grep -A2 'Speaker__sink:playback'
```

A healthy chain looks like `ee_soe_output_level → Speaker__sink`. If the
hardware sink has no inputs while an app is playing, that is the bug. Fix:
turn off global bypass (the power-button icon in the top bar, or
`easyeffects -b 2`), load a preset, and confirm the chain reappears.

**The chain sink exists but nothing sounds corrected.**
`bash scripts/measure-loudness.sh` settles it: a DSP gain near 0 dB with a flat
response means the graph loaded without its plugins. Look for the reason with
`journalctl --user -u pipewire --since '5 min ago' | grep -iE 'filter|lv2|error'`
- the usual cause is a missing `lsp-plugins-lv2` or an `.irs` path in the conf
that points somewhere that no longer exists.

**Convolver reports "file not found" or plays silence.**
The `.irs` files must be in the `irs/` subdirectory of the EasyEffects data dir,
and the filename must match the preset's `kernel-name` exactly - case-sensitive.

**Everything is quiet even with EasyEffects off.**
Run `dolby_to_easyeffects.py --speaker-info`. A flagged amplifier-firmware error
means your distribution is missing this machine's speaker firmware, which no
preset can fix.

**A/B testing.** A `Nothing` preset ships alongside the Dolby ones - an empty
chain. Switching `Dolby-Game-Warm` ↔ `Nothing` is a clean comparison against
untreated output.

---

## How it works

DAX3 is Dolby's Windows kernel-mode audio pipeline. The per-device XML in the
driver contains the complete tuning: IEQ target curves, audio-optimizer per-band
corrections, PEQ coefficients, multiband compressor tuning, regulator thresholds
and dialog enhancer amounts - one full set per profile.

The converter maps that onto an EasyEffects chain:

1. **IEQ + audio optimizer → minimum-phase FIR**, exported as a `.irs` impulse
   response for the Convolver. Minimum-phase keeps latency low, at the cost of
   some phase non-linearity in the bass.
2. **PEQ → Equalizer**
3. **Compressor tuning → Multiband Compressor**
4. **Regulator thresholds → per-band limiter** (a second MBC instance)
5. **Brickwall limiter** at −1 dBFS
6. **Profile flags → plugin enable/bypass**, so stereo widening and dialog
   enhancement appear only in the profiles that use them.

Autogain ships **bypassed**. It implements Dolby's volume leveler, which on
Windows is steered by a signal classifier that has no Linux equivalent; run
open-loop it boosts quiet passages that then clip on transients.

Because this reads Lenovo's own measured tuning data, it is more faithful than
deriving correction from a microphone measurement: no room acoustics, no
calibration error, and it recovers the compressor and limiter settings that a
measurement cannot see at all.

---

## Credits and sources

- **[mister2d/thinkpad-linux-audio](https://github.com/mister2d/thinkpad-linux-audio/tree/main)**
  - the project this is modelled on, and the source of the documentation
  structure and the original `identify-hardware.sh` / `generate-presets.sh`.
  Its assets target the ThinkPad Z16 Gen 1; the scripts here are adapted
  versions (see the header comment in each for what changed and why).
- **[antoinecellerier/speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects)**
  - `dolby_to_easyeffects.py`, which does the actual XML → FIR → preset
  conversion. All the DSP work is theirs.
- **[EasyEffects](https://github.com/wwmm/easyeffects)** - the PipeWire plugin
  host that runs the chain.
Both upstream projects are MIT-licensed, and so are the scripts and
documentation here - see [LICENSE](LICENSE). The tuning data is a separate
matter: the XML, the impulse responses, the presets and the filter-chain conf
are © Lenovo / Dolby, extracted from the driver package for interoperability on
hardware that already ships with it, and the MIT licence does **not** cover
them. LICENSE spells out the scope. Mirror or fork at your own discretion.

[issue #23]: https://github.com/antoinecellerier/speaker-tuning-to-easyeffects/issues/23
