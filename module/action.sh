#!/system/bin/sh
# Magisk "Action" button -> show status via the control script.
if [ -x /data/adb/riti-harden ]; then
    /data/adb/riti-harden status
else
    echo "riti-harden not found at /data/adb/. Reboot once after install."
fi
