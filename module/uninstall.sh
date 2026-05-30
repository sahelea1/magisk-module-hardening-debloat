#!/system/bin/sh
# Runs when the module is removed. Stop the daemon and leave USB in a sane,
# usable state. Config/log are preserved for audit unless you remove them.
MODID="riti_harden"
PIDFILE="/dev/riti_harden.pid"

# Stop the daemon by PID (robust), with a name-based fallback.
[ -f "$PIDFILE" ] && kill "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null
pkill -f "modules/$MODID/service.sh" 2>/dev/null

# Restore usable USB and clear the no-data boot override.
svc usb setFunctions mtp,adb >/dev/null 2>&1
setprop sys.usb.config mtp,adb >/dev/null 2>&1
resetprop --delete persist.sys.usb.config >/dev/null 2>&1 || setprop persist.sys.usb.config mtp >/dev/null 2>&1

# Re-enable anything we disabled via debloat, so removing the module fully
# reverts the device. (Reads /data/adb/riti-debloat.disabled.)
if [ -f /data/adb/riti-debloat.disabled ]; then
    while IFS= read -r p; do
        [ -z "$p" ] && continue
        pm enable "$p" >/dev/null 2>&1 || cmd package install-existing "$p" >/dev/null 2>&1
    done < /data/adb/riti-debloat.disabled
fi

# Remove the helper scripts we installed outside the module.
rm -f /data/adb/riti-harden /data/adb/riti-debloat 2>/dev/null
# Remove the WebUI passphrase credential (module-specific secret).
rm -f /data/adb/riti-harden.auth 2>/dev/null

# Config + logs are intentionally kept. To purge them too, uncomment:
# rm -f /data/adb/riti-harden.conf /data/adb/riti-harden.log \
#       /data/adb/riti-harden.daily /data/adb/riti-debloat.disabled 2>/dev/null
exit 0
