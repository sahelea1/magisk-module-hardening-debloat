# riti-harden

> Best-effort, **GrapheneOS-inspired** hardening for a rooted stock Android
> phone (built around the **Moto G56 5G**, Android 15) with an **unlocked
> bootloader** and Magisk. Safe-by-default, fully configurable, fully reversible
> — with a polished WebUI for the parts you actually want to touch.

`riti-harden` is a single Magisk module that:

- **Cuts USB data** while the device is locked / screen-off, so a locked phone
  plugged into a computer or malicious cable exposes far less. Charging still
  works.
- **Auto-reboots to BFU** (Before First Unlock) after a configurable locked
  timeout, and optionally on a daily schedule. BFU is the strongest at-rest
  state because the disk-encryption keys are not in memory.
- Applies safer stock settings: hides private lockscreen notifications, blocks
  user-switching from the lockscreen, optionally sets Private DNS, optionally
  disables BT/NFC/ADB at boot.
- Ships a curated, fully reversible **debloat** that disables (never deletes)
  preloaded junk like Facebook stubs, Temu, TikTok variants, OEM telemetry, …
  while a hard guard refuses to touch telephony / emergency / SystemUI / GMS /
  launcher / camera / thermal / MediaTek platform.
- Provides a polished **WebUI** (works in MMRL & WebUI X) with per-setting
  explanations behind a tappable **ⓘ** button, three one-tap presets, an app
  picker, and a passphrase-gated **Apply**.

> This is **not** GrapheneOS. See _What this can and cannot do_ below for an
> honest comparison. If your threat model truly needs GrapheneOS-level
> guarantees, the right answer is a Pixel + GrapheneOS.

---

## Contents

- [What this can and cannot do vs GrapheneOS](#what-this-can-and-cannot-do-vs-grapheneos)
- [⚠️ Bootloader / verified boot / encryption — read this](#%EF%B8%8F-bootloader--verified-boot--encryption--read-this)
- [Install](#install)
- [WebUI walkthrough](#webui-walkthrough)
- [Configure](#configure)
- [`riti-harden` — control & status](#riti-harden--control--status)
- [`riti-debloat` — safe, reversible debloat](#riti-debloat--safe-reversible-debloat)
- [Presets](#presets)
- [Testing checklist](#testing-checklist)
- [Emergency recovery](#emergency-recovery)
- [Uninstall](#uninstall)
- [Edge cases handled](#edge-cases-handled)
- [Troubleshooting lock detection](#troubleshooting-lock-detection)
- [Repository layout](#repository-layout)

---

## What this can and cannot do vs GrapheneOS

**It can (best-effort, from userspace + root):**

- USB-data lockdown while the device is locked or the screen is off.
- AFU → BFU auto-reboot after an idle timeout, plus an optional daily reboot.
- Safer stock settings (lockscreen, USB defaults, optional Private DNS,
  optional BT/NFC/ADB-off at boot).
- A safe, reversible debloat workflow (`pm disable-user`, never `pm uninstall`)
  with a protected list that refuses to touch telephony / emergency / SystemUI
  / GMS / launcher / camera / thermal / MediaTek packages.
- A polished WebUI gated by a passphrase on every Apply.

**It cannot (these need a real custom OS like GrapheneOS):**

- It does **not** give you a verified-boot chain rooted in *your* keys, a
  hardened kernel/libc/malloc, per-app network/sensor permissions, a hardened
  WebView (Vanadium), exploit mitigations, attestation, or a truly locked
  bootloader with your own AVB key.
- Root + Magisk itself **increases** attack surface in some ways. This module
  reduces *exposure*; it does not transform the OS.
- USB-data control here is a userspace polling daemon reacting to lock state,
  not a kernel/HAL-enforced port control. There is a small reaction window and
  it depends on lock-state detection working on your build.

---

## ⚠️ Bootloader / verified boot / encryption — read this

- **Do NOT relock the bootloader while running Magisk-patched boot/init_boot.**
  Without a proper custom AVB key flow for *this exact device*, relocking with
  a modified boot image is a very high brick / bootloop risk. Safe states:
  - locked bootloader + untouched stock firmware → OK
  - **unlocked bootloader + Magisk → OK (this is your setup)**
  - locked bootloader + Magisk-patched boot → **dangerous, don’t**
- `riti-harden` keeps **SELinux enforcing**. It never runs `setenforce 0`.
- It does **not** disable verified boot / dm-verity / AVB.
- It does **not** disable or weaken encryption. The AFU→BFU reboot feature
  *relies* on encryption to be meaningful.
- No random binary blobs: everything here is plain POSIX shell for Android’s
  `/system/bin/sh`, plus one static HTML/CSS/JS WebUI.

---

## Install

1. Copy the module ZIP to the phone (build it with `make zip`, or download a
   release).
2. Magisk app → **Modules** → **Install from storage** → pick the ZIP.
3. **Reboot.**
4. Open the module in **MMRL** or **WebUI X** and tap its WebUI tile, **or**
   from a root shell (`adb shell` then `su`, or a terminal app + `su`):

   ```sh
   /data/adb/riti-harden status
   ```

On update, your `/data/adb/riti-harden.conf` is **preserved**; any brand-new
options are appended with their defaults (your existing values are untouched).

If you previously had the legacy `moto-hardener` package installed, the
installer auto-migrates `/data/adb/moto-hardener.*` → `/data/adb/riti-harden.*`
and `/data/adb/moto-debloat.disabled` → `/data/adb/riti-debloat.disabled`, so
your config and debloat history carry over.

---

## WebUI walkthrough

Open the module in MMRL or WebUI X. The WebUI has two tabs:

### Hardening tab
- **Three preset chips** at the top: Balanced, Paranoid, Defaults. Tap one to
  stage that set of values into the form. Nothing is saved until you tap
  **Apply**.
- **Six cards**, one per setting group:
  1. USB data lockdown
  2. Auto-reboot to BFU
  3. Lockscreen & system settings
  4. Boot defaults
  5. Private DNS
  6. Debloat & logging
- Every setting has a small **ⓘ** button. Tap it to expand an inline panel
  explaining *what* the setting does, *why* you might want it, a *tip*, and
  (for risky ones) a *caution*. The raw config key is shown so you can
  cross-reference with `/data/adb/riti-harden.conf`.

### Apps tab
- Lists every installed package, grouped by Motorola / Games / Third-party /
  Google / Android system / MediaTek.
- Tick a package to disable it on Apply; untick to re-enable it.
- 🔒 = guard-protected (telephony, emergency, SystemUI, launcher, camera,
  GMS, thermal, MediaTek platform, …). These can never be disabled by the
  module, even if you manually list them in the config.
- Live search box, count of selected packages.

### Apply flow
- Tap **Apply changes** → the WebUI asks for your passphrase.
- First Apply makes you **set** a passphrase (salted SHA-256, stored at
  `/data/adb/riti-harden.auth`, mode `0600`).
- Every Apply after that **re-asks** for the same passphrase. The control
  binary verifies it server-side, so the CLI path is gated too — not just the
  UI.

---

## Configure

Editable config: **`/data/adb/riti-harden.conf`**
(parsed safely — a typo just falls back to that key’s default; it can’t break
the daemon). The daemon **auto-reloads within ~3s** when you edit it, or run
`riti-harden harden-now`.

Key options (full list with comments is inside the file):

| Key | Default | Meaning |
|---|---|---|
| `USB_LOCKDOWN` | `1` | Charge-only while screen-off/locked |
| `USB_UNLOCKED_FUNCTIONS` | `adb` | `none` / `adb` / `mtp,adb` / `ptp,adb` when unlocked |
| `USB_HARD_OFF` | `0` | Aggressive configfs UDC unbind (use only if needed) |
| `AUTO_REBOOT_AFTER_LOCKED_MIN` | `240` | Mins locked-after-unlock → reboot to BFU (`0`=off) |
| `REBOOT_MIN_UPTIME_SEC` | `600` | Never auto-reboot before this uptime |
| `DAILY_REBOOT` / `_HOUR` / `_MINUTE` | `0` / `4` / `30` | Optional fixed daily reboot |
| `APPLY_BASIC_SETTINGS` | `1` | Master switch for the settings tweaks below |
| `HIDE_LOCKSCREEN_PRIVATE_NOTIFICATIONS` | `1` | |
| `HARDEN_LOCKSCREEN_USERS` | `1` | No user add/switch from lockscreen |
| `REDUCE_ANIMATIONS` | `0` | Cosmetic |
| `SET_DEFAULT_USB_NONE` | `0` | Boot-time no-data default (off for safety) |
| `DISABLE_BT_NFC_AT_BOOT` | `0` | |
| `DISABLE_ADB_AT_BOOT` | `0` | **Off** — can lock you out of ADB recovery |
| `PRIVATE_DNS_MODE` / `_HOST` | `keep` | `keep` / `off` / `opportunistic` / `hostname` |
| `DEBLOAT_ON_BOOT` | `1` | Re-apply `DEBLOAT_PACKAGES` every boot |
| `DEBLOAT_PACKAGES` | curated | Packages for `riti-debloat apply` |
| `LOGGING` | `1` | Write `/data/adb/riti-harden.log` (auto-rotated) |

---

## `riti-harden` — control & status

```
riti-harden status                # config + live lock/USB/security state
riti-harden balanced              # apply the balanced preset
riti-harden paranoid              # apply the paranoid preset
riti-harden default               # reset to shipped defaults
riti-harden enable-usb-lockdown
riti-harden disable-usb-lockdown  # also restores USB data now
riti-harden restore-usb [funcs]   # default mtp,adb — your panic button
riti-harden harden-now            # reload + re-apply settings now
riti-harden reboot-bfu            # reboot to BFU now
riti-harden logs [N]              # last N log lines (default 80)
riti-harden conf                  # print the active config file
riti-harden debloat <args>        # passthrough to riti-debloat
riti-harden set-pass <new> [old]  # set/change the WebUI passphrase from CLI
```

The Magisk app’s **Action** button also runs `status`.

WebUI JSON endpoints (used internally):
`web-state`, `web-apply <b64pass> <b64payload>`, `web-setpass <b64new> [<b64old>]`.

---

## `riti-debloat` — safe, reversible debloat

Never deletes. Uses `pm disable-user --user 0` and refuses to touch a protected
list (telephony / IMS / carrier / emergency-alerts / SystemUI / Settings / GMS
/ launcher / camera / thermal / MediaTek / …).

```sh
riti-debloat suggest          # candidates actually present on YOUR device
# review, then put the ones you want into DEBLOAT_PACKAGES in the conf
riti-debloat apply            # disable them
riti-debloat restore all      # re-enable everything we disabled
riti-debloat restore <pkg>    # re-enable one
riti-debloat list disabled    # see disabled packages
riti-debloat protected        # see the never-touch list
```

A record of what was disabled is kept at `/data/adb/riti-debloat.disabled`
so `restore all` always works even after a reboot.

The WebUI also drives `riti-debloat sync` on Apply: it disables everything in
your list (guarded) and re-enables anything previously disabled that you have
now unticked. So unticking a package and tapping Apply genuinely re-enables it.

---

## Presets

Apply live, no reboot needed:

```sh
riti-harden balanced   # USB=adb, AFU=240m, no daily reboot, ADB left on
riti-harden paranoid   # USB=none, AFU=60m,  daily reboot on, ADB off at boot
riti-harden default    # reset to shipped defaults
```

The WebUI exposes the same three as chips at the top of the Hardening tab.

---

## Testing checklist

Do these right after install:

1. `riti-harden status` — daemon "running", SELinux "Enforcing", encryption
   present, verified-boot reported.
2. Unlock phone, plug into a PC → confirm `adb devices` / MTP behaves per your
   `USB_UNLOCKED_FUNCTIONS`.
3. Lock the phone / turn screen off → within a few seconds the data connection
   should drop (charging continues). Re-check `adb devices` shows
   offline/none.
4. `riti-harden logs` — confirm `usb -> ...` transitions are logged.
5. (Optional) Set `AUTO_REBOOT_AFTER_LOCKED_MIN` low (try `REBOOT_MIN_UPTIME_SEC=60`
   plus a small `AFTER_LOCKED_MIN` for a test), unlock once, lock, wait → it
   should reboot to BFU. **Reset to sane values afterwards.**
6. Verify lock detection: `dumpsys window | grep -i keyguard` and
   `dumpsys trust`. If status shows Keyguard "unknown" in both locked and
   unlocked states, your build may use different strings — see
   [Troubleshooting](#troubleshooting-lock-detection).

---

## Emergency recovery

**Quickest** (USB stuck off / can’t connect) — unlock the phone, then in any
root terminal:

```sh
/data/adb/riti-harden restore-usb mtp,adb
```

**Disable the whole module** (survives reboot):

```sh
touch /data/adb/modules/riti_harden/disable
reboot
```

**If you locked yourself out of ADB** (e.g. set `DISABLE_ADB_AT_BOOT=1`) —
unlock the phone, use a local terminal app with `su`:

```sh
settings put global adb_enabled 1
/data/adb/riti-harden disable-usb-lockdown
```

**Kill just the USB-lockdown daemon without removing the module:**

```sh
kill "$(cat /dev/riti_harden.pid)" 2>/dev/null
/data/adb/riti-harden restore-usb mtp,adb
# and set USB_LOCKDOWN=0 in the conf so it stays off
```

**Full reset from recovery / no boot:** boot to recovery, or use Magisk’s
"remove modules" safe mode (Magisk auto-disables modules if you hold Volume
Down during early boot on many setups), or delete
`/data/adb/modules/riti_harden` from a root/recovery shell.

---

## Uninstall

Remove the module in the Magisk app (or delete the module folder). The shipped
`uninstall.sh`:

- stops the daemon,
- restores `mtp,adb` USB,
- clears the no-data boot override,
- re-enables every package we disabled via debloat,
- removes `/data/adb/riti-harden`, `/data/adb/riti-debloat`, and the WebUI
  passphrase file.

Your config and logs are kept for audit; the file lists the one-liner to purge
them.

---

## Edge cases handled

- **ADB lockout** — ADB is left enabled by default; `restore-usb` and the
  emergency steps recover it; paranoid mode warns about it.
- **Boot loop** — all logic runs in `late_start` `service.sh`; `post-fs-data.sh`
  is empty, so module bugs can’t block boot.
- **Reboot loop** — the AFU timer lives in memory only and requires a
  *positively detected unlock* this boot; after a reboot the device is
  BFU/never-unlocked, so the condition is false. Plus a minimum-uptime guard
  and a 2-sample confirmation with screen-off requirement.
- **False lock detection** — multi-source detection; uncertainty is treated as
  "locked" for USB (fail safe) but never advances the reboot timer; reboot is
  re-confirmed after a short delay and only with the screen off.
- **USB not restoring** — multiple back-ends tried (`svc` / `cmd` / `setprop`,
  plus optional UDC), and `restore-usb` is a manual override.
- **Config syntax errors** — config is parsed key-by-key, never `source`d.
- **Module update** — config preserved; new keys appended with defaults; legacy
  `moto-hardener.*` paths auto-migrated.

---

## Troubleshooting lock detection

If `riti-harden status` shows Keyguard "unknown", capture the real strings:

```sh
dumpsys window | grep -iE 'keyguard|lockscreen|dream'
dumpsys trust
```

Then send the line that flips between locked/unlocked. The `is_locked()`
matcher in `service.sh` can be extended with that pattern. The daemon’s
failure mode is safe (USB stays off, no spurious reboots), so a mismatch makes
USB overly strict rather than insecure — use `restore-usb` meanwhile.

---

## Repository layout

```
.
├── module/                  # the actual Magisk module
│   ├── module.prop          # id=riti_harden, version, description
│   ├── customize.sh         # one-shot installer logic
│   ├── post-fs-data.sh      # empty by design
│   ├── service.sh           # late_start daemon (USB, AFU/BFU, settings)
│   ├── action.sh            # Magisk Action button -> status
│   ├── uninstall.sh         # full revert
│   ├── bin/
│   │   ├── riti-harden      # control CLI + WebUI JSON endpoints
│   │   └── riti-debloat     # safe, reversible debloat helper
│   ├── config/
│   │   └── riti-harden.conf # default config (template)
│   ├── webroot/
│   │   └── index.html       # polished WebUI (MMRL / WebUI X)
│   └── META-INF/com/google/android/   # standard Magisk installer wrapper
├── Makefile                 # `make zip` builds the installable ZIP
└── README.md                # this file
```

### Build the installable ZIP

```sh
make zip          # -> riti-harden-v0.5.0.zip
```

Or by hand:

```sh
cd module && zip -r9 ../riti-harden.zip . -x '*.DS_Store' '*/.git*'
```

---

## License & credits

POSIX shell + a single static HTML/CSS/JS page. No binary blobs, no network
dependencies, no telemetry. Hardened defaults inspired by GrapheneOS but —
again — `riti-harden` is **not** GrapheneOS and does not pretend to be.
