#!/system/bin/sh
#
# Runs once during module installation.

ui_print " "
ui_print "  riti-harden  v0.5.0"
ui_print "  ------------------------------------------------"
ui_print "  GrapheneOS-ish hardening for rooted stock Android"
ui_print " "
ui_print "  What it does:"
ui_print "   - USB data off while screen-off / locked"
ui_print "   - Auto-reboot to BFU after a locked timeout"
ui_print "   - Safer lockscreen / USB / Private DNS defaults"
ui_print "   - Curated, fully reversible auto-debloat at boot"
ui_print "   - Polished WebUI (MMRL / WebUI X) with per-setting"
ui_print "     explanations, gated by a passphrase on every Apply"
ui_print "   - riti-harden  (live control + status)"
ui_print "   - riti-debloat (safe, reversible debloat)"
ui_print " "

CONF="/data/adb/riti-harden.conf"
TEMPLATE="$MODPATH/config/riti-harden.conf"

# 1) Config: create on first install, PRESERVE on update.
if [ ! -f "$CONF" ]; then
    cp "$TEMPLATE" "$CONF" 2>/dev/null
    chmod 600 "$CONF" 2>/dev/null
    ui_print "  - Created $CONF"
else
    ui_print "  - Kept existing $CONF (not overwritten)"
    # Migrate: append any NEW keys introduced by this version, without
    # touching the user's existing values.
    grep -E '^[A-Z_]+=' "$TEMPLATE" | cut -d= -f1 | while read -r k; do
        grep -qE "^[[:space:]]*${k}[[:space:]]*=" "$CONF" || {
            line="$(grep -E "^$k=" "$TEMPLATE" | head -n1)"
            echo "$line" >> "$CONF"
            ui_print "    + added new option: $k"
        }
    done
fi

# 1a) Cross-version migration: rename any legacy moto-hardener.* files so
#     upgraders from the previous package keep their config and history.
for src_dst in \
    "/data/adb/moto-hardener.conf:/data/adb/riti-harden.conf" \
    "/data/adb/moto-hardener.log:/data/adb/riti-harden.log" \
    "/data/adb/moto-hardener.daily:/data/adb/riti-harden.daily" \
    "/data/adb/moto-hardener.auth:/data/adb/riti-harden.auth" \
    "/data/adb/moto-debloat.disabled:/data/adb/riti-debloat.disabled"; do
    s="${src_dst%%:*}"; d="${src_dst##*:}"
    if [ -f "$s" ] && [ ! -f "$d" ]; then
        mv "$s" "$d" 2>/dev/null && ui_print "  - Migrated $s -> $d"
    fi
done

# 1b) Wi-Fi REPAIR: legacy versions set wifi_scan_always_enabled=0,
#     which could break Wi-Fi on some Moto builds. Restore Android defaults
#     and purge the obsolete option from the user's config.
settings put global wifi_scan_always_enabled 1 >/dev/null 2>&1
settings put global ble_scan_always_enabled  1 >/dev/null 2>&1
if [ -f "$CONF" ]; then
    sed -i '/^[[:space:]]*DISABLE_BACKGROUND_SCANNING[[:space:]]*=/d' "$CONF" 2>/dev/null
fi

# 2) Install the on-device helper scripts outside the module so they survive
#    even if the module is later disabled.
for tool in riti-harden riti-debloat; do
    cp "$MODPATH/bin/$tool" "/data/adb/$tool" 2>/dev/null
    chmod 700 "/data/adb/$tool" 2>/dev/null
    chown 0:0 "/data/adb/$tool" 2>/dev/null
    ui_print "  - Installed /data/adb/$tool"
done

ui_print " "
ui_print "  After reboot, from a root shell run:"
ui_print "    /data/adb/riti-harden status"
ui_print " "
ui_print "  GRAPHICAL UI: open this module in MMRL or WebUI X and tap"
ui_print "  its WebUI to tweak hardening + pick apps. First Apply asks"
ui_print "  you to set a passphrase (required for every Apply after that)."
ui_print "  Or set it now:  /data/adb/riti-harden set-pass <yourpass>"
ui_print " "
ui_print "  EMERGENCY DISABLE (if anything misbehaves):"
ui_print "    touch /data/adb/modules/riti_harden/disable"
ui_print "    reboot"
ui_print " "

# 3) Permissions.
set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh"     0 0 0755
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/action.sh"      0 0 0755
set_perm "$MODPATH/uninstall.sh"   0 0 0755
set_perm "$MODPATH/bin/riti-harden"  0 0 0755
set_perm "$MODPATH/bin/riti-debloat" 0 0 0755

# 4) Debloat: if the user has not set their own DEBLOAT_PACKAGES (empty/missing),
#    seed it from the shipped curated list. A user's custom list is respected.
cur="$(grep -E '^[[:space:]]*DEBLOAT_PACKAGES[[:space:]]*=' "$CONF" 2>/dev/null | head -n1 | cut -d= -f2- | sed 's/#.*//' | tr -d '[:space:]')"
if [ -z "$cur" ]; then
    newline="$(grep -E '^[[:space:]]*DEBLOAT_PACKAGES[[:space:]]*=' "$TEMPLATE" | head -n1)"
    if grep -qE '^[[:space:]]*DEBLOAT_PACKAGES[[:space:]]*=' "$CONF" 2>/dev/null; then
        tmp="$CONF.tmp.$$"
        while IFS= read -r ln; do
            case "$ln" in
                DEBLOAT_PACKAGES=*|*DEBLOAT_PACKAGES\ =*) echo "$newline" ;;
                *) echo "$ln" ;;
            esac
        done < "$CONF" > "$tmp" && mv "$tmp" "$CONF"
    else
        echo "$newline" >> "$CONF"
    fi
    chmod 600 "$CONF" 2>/dev/null
    ui_print "  - Seeded curated debloat list"
fi

# 5) Apply debloat now so it takes effect without waiting for a reboot.
if [ -x /data/adb/riti-debloat ] && pm list packages >/dev/null 2>&1; then
    out="$(/data/adb/riti-debloat apply 2>/dev/null)"
    n="$(printf '%s\n' "$out" | grep -c '^disabled:')"
    s="$(printf '%s\n' "$out" | grep -c '^SKIP')"
    ui_print "  - Debloat: disabled $n package(s) now ($s skipped/absent)"
    ui_print "    Undo anytime: /data/adb/riti-debloat restore all"
else
    ui_print "  - Debloat list ready; will apply on first boot"
fi
ui_print " "
