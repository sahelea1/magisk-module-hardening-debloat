#!/system/bin/sh
#
# riti-harden - background daemon (late_start service mode)
#
# Responsibilities:
#   - USB data lockdown while screen off OR keyguard locked
#   - Restore configured USB functions only when screen-on AND unlocked
#   - Auto-reboot to BFU after the device has been unlocked once and then
#     stays locked + screen-off for a configured timeout
#   - Optional daily reboot at a fixed local time
#   - Apply safer stock settings on boot / on config change
#
# Design notes:
#   - Runs AFTER boot in late_start service mode, so a bug here cannot
#     prevent boot.
#   - State that decides reboots is held in memory only, never persisted,
#     so a reboot can never trigger another reboot (no loop).
#   - Config is parsed safely (never sourced) so a syntax error cannot
#     break the daemon.

MODDIR="${0%/*}"
CONF="/data/adb/riti-harden.conf"
DEFAULT_CONF="$MODDIR/config/riti-harden.conf"
LOG="/data/adb/riti-harden.log"
PIDFILE="/dev/riti_harden.pid"             # /dev is tmpfs -> cleared on reboot
LAST_DAILY="/data/adb/riti-harden.daily"
DEBLOAT_DONE="/dev/riti_debloat.done"       # tmpfs -> re-runs once per boot
LOG_MAX_BYTES=262144                        # 256 KiB cap

CONF_MTIME=""

# ---------------------------------------------------------------------------
# Logging (bounded)
# ---------------------------------------------------------------------------
log_msg() {
    [ "${LOGGING:-1}" = "1" ] || return 0
    echo "$(date '+%F %T') $*" >> "$LOG" 2>/dev/null
    sz=$(stat -c %s "$LOG" 2>/dev/null || echo 0)
    if [ "$sz" -gt "$LOG_MAX_BYTES" ] 2>/dev/null; then
        tail -n 400 "$LOG" > "$LOG.tmp" 2>/dev/null && mv "$LOG.tmp" "$LOG" 2>/dev/null
    fi
}

# ---------------------------------------------------------------------------
# Safe config reader: never sources the file, so typos cannot break us.
#   read_conf KEY DEFAULT
# ---------------------------------------------------------------------------
read_conf() {
    key="$1"; def="$2"; val=""
    if [ -f "$CONF" ]; then
        val="$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$CONF" 2>/dev/null | head -n1 | cut -d= -f2-)"
        val="${val%%#*}"
        val="$(printf '%s' "$val" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e "s/^[\"']//" -e "s/[\"']$//")"
    fi
    if [ -n "$val" ]; then printf '%s' "$val"; else printf '%s' "$def"; fi
}

load_conf() {
    USB_LOCKDOWN="$(read_conf USB_LOCKDOWN 1)"
    USB_UNLOCKED_FUNCTIONS="$(read_conf USB_UNLOCKED_FUNCTIONS adb)"
    USB_HARD_OFF="$(read_conf USB_HARD_OFF 0)"
    AUTO_REBOOT_AFTER_LOCKED_MIN="$(read_conf AUTO_REBOOT_AFTER_LOCKED_MIN 240)"
    REBOOT_MIN_UPTIME_SEC="$(read_conf REBOOT_MIN_UPTIME_SEC 600)"
    DAILY_REBOOT="$(read_conf DAILY_REBOOT 0)"
    DAILY_REBOOT_HOUR="$(read_conf DAILY_REBOOT_HOUR 4)"
    DAILY_REBOOT_MINUTE="$(read_conf DAILY_REBOOT_MINUTE 30)"
    APPLY_BASIC_SETTINGS="$(read_conf APPLY_BASIC_SETTINGS 1)"
    HIDE_LOCKSCREEN_PRIVATE_NOTIFICATIONS="$(read_conf HIDE_LOCKSCREEN_PRIVATE_NOTIFICATIONS 1)"
    SET_DEFAULT_USB_NONE="$(read_conf SET_DEFAULT_USB_NONE 0)"
    HARDEN_LOCKSCREEN_USERS="$(read_conf HARDEN_LOCKSCREEN_USERS 1)"
    REDUCE_ANIMATIONS="$(read_conf REDUCE_ANIMATIONS 0)"
    DISABLE_BT_NFC_AT_BOOT="$(read_conf DISABLE_BT_NFC_AT_BOOT 0)"
    DISABLE_ADB_AT_BOOT="$(read_conf DISABLE_ADB_AT_BOOT 0)"
    PRIVATE_DNS_MODE="$(read_conf PRIVATE_DNS_MODE keep)"
    PRIVATE_DNS_HOST="$(read_conf PRIVATE_DNS_HOST '')"
    DEBLOAT_ON_BOOT="$(read_conf DEBLOAT_ON_BOOT 1)"
    LOGGING="$(read_conf LOGGING 1)"

    echo "$AUTO_REBOOT_AFTER_LOCKED_MIN" | grep -qE '^[0-9]+$' || AUTO_REBOOT_AFTER_LOCKED_MIN=240
    echo "$REBOOT_MIN_UPTIME_SEC"        | grep -qE '^[0-9]+$' || REBOOT_MIN_UPTIME_SEC=600
    echo "$DAILY_REBOOT_HOUR"            | grep -qE '^[0-9]+$' || DAILY_REBOOT_HOUR=4
    echo "$DAILY_REBOOT_MINUTE"          | grep -qE '^[0-9]+$' || DAILY_REBOOT_MINUTE=30
}

maybe_reload_conf() {
    m="$(stat -c %Y "$CONF" 2>/dev/null || echo 0)"
    if [ "$m" != "$CONF_MTIME" ]; then
        CONF_MTIME="$m"
        load_conf
        log_msg "config (re)loaded"
        apply_basic_settings
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# State detection (multi-source, version tolerant)
# ---------------------------------------------------------------------------
screen_on() {
    p="$(dumpsys power 2>/dev/null)"
    echo "$p" | grep -qE 'mWakefulness=Awake' && return 0
    echo "$p" | grep -qE 'Display Power: state=ON' && return 0
    echo "$p" | grep -qE 'mScreenOn=true' && return 0
    echo "$p" | grep -qE 'state=ON' && return 0
    return 1
}

# Returns 0 (true) if the keyguard is locked.
# Tries several sources; if it cannot tell, errs on the side of "locked"
# (USB stays off) but such uncertainty never advances the reboot timer
# because the reboot timer only counts from a *positively detected* unlock.
is_locked() {
    w="$(dumpsys window 2>/dev/null)"
    echo "$w" | grep -qE 'mDreamingLockscreen=true|mShowingLockscreen=true|isStatusBarKeyguard=true|mKeyguardShowing=true|[Kk]eyguardShowing=true|mInputRestricted=true' && return 0
    echo "$w" | grep -qE 'mDreamingLockscreen=false|mShowingLockscreen=false|mKeyguardShowing=false|[Kk]eyguardShowing=false' && return 1
    t="$(dumpsys trust 2>/dev/null)"
    echo "$t" | grep -qiE 'deviceLocked=1|isDeviceLocked=true' && return 0
    echo "$t" | grep -qiE 'deviceLocked=0|isDeviceLocked=false' && return 1
    return 0   # uncertain -> treat as locked (secure default)
}

uptime_s() {
    cut -d. -f1 /proc/uptime 2>/dev/null || echo 0
}

# ---------------------------------------------------------------------------
# USB control (robust, tries multiple back-ends)
# ---------------------------------------------------------------------------
usb_data_off() {
    svc usb setFunctions >/dev/null 2>&1
    cmd usb set-functions "" >/dev/null 2>&1
    setprop sys.usb.config none >/dev/null 2>&1
    if [ "$USB_HARD_OFF" = "1" ]; then
        for g in /config/usb_gadget/*; do
            [ -e "$g/UDC" ] && echo "" > "$g/UDC" 2>/dev/null
        done
    fi
}

usb_data_on() {
    f="$1"
    case "$f" in
        none|""|charge|charging) usb_data_off; return ;;
    esac
    if [ "$USB_HARD_OFF" = "1" ]; then
        for g in /config/usb_gadget/*; do
            ctrl="$(getprop sys.usb.controller 2>/dev/null)"
            [ -n "$ctrl" ] && [ -e "$g/UDC" ] && echo "$ctrl" > "$g/UDC" 2>/dev/null
        done
    fi
    svc usb setFunctions "$f" >/dev/null 2>&1
    cmd usb set-functions "$f" >/dev/null 2>&1
    setprop sys.usb.config "$f" >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Safer stock settings (idempotent; re-applied on config change)
# ---------------------------------------------------------------------------
apply_basic_settings() {
    [ "$APPLY_BASIC_SETTINGS" = "1" ] || return 0

    if [ "$HIDE_LOCKSCREEN_PRIVATE_NOTIFICATIONS" = "1" ]; then
        settings put secure lock_screen_allow_private_notifications 0 >/dev/null 2>&1
        settings put secure lock_screen_show_silent_notifications 0 >/dev/null 2>&1
    fi

    if [ "$HARDEN_LOCKSCREEN_USERS" = "1" ]; then
        settings put global add_users_when_locked 0 >/dev/null 2>&1
        settings put global user_switcher_enabled 0 >/dev/null 2>&1
    fi

    if [ "$REDUCE_ANIMATIONS" = "1" ]; then
        settings put global window_animation_scale 0 >/dev/null 2>&1
        settings put global transition_animation_scale 0 >/dev/null 2>&1
        settings put global animator_duration_scale 0 >/dev/null 2>&1
    fi

    if [ "$SET_DEFAULT_USB_NONE" = "1" ]; then
        setprop persist.sys.usb.config none >/dev/null 2>&1
    fi

    if [ "$DISABLE_BT_NFC_AT_BOOT" = "1" ]; then
        svc bluetooth disable >/dev/null 2>&1
        svc nfc disable >/dev/null 2>&1
    fi

    if [ "$DISABLE_ADB_AT_BOOT" = "1" ]; then
        settings put global adb_enabled 0 >/dev/null 2>&1
    fi

    case "$PRIVATE_DNS_MODE" in
        off)
            settings put global private_dns_mode off >/dev/null 2>&1 ;;
        opportunistic|auto)
            settings put global private_dns_mode opportunistic >/dev/null 2>&1 ;;
        hostname)
            if [ -n "$PRIVATE_DNS_HOST" ]; then
                settings put global private_dns_specifier "$PRIVATE_DNS_HOST" >/dev/null 2>&1
                settings put global private_dns_mode hostname >/dev/null 2>&1
            fi ;;
        keep|*) : ;;
    esac

    log_msg "basic settings applied"
}

# ---------------------------------------------------------------------------
# Boot-time debloat (optional; idempotent; uses the protected guard in
# riti-debloat so it can never disable telephony/SystemUI/launcher/etc.)
# ---------------------------------------------------------------------------
run_boot_debloat() {
    [ "${DEBLOAT_ON_BOOT:-1}" = "1" ] || return 0
    [ -f "$DEBLOAT_DONE" ] && return 0
    [ -x /data/adb/riti-debloat ] || { log_msg "debloat: /data/adb/riti-debloat missing"; return 0; }

    i=0
    while [ "$i" -lt 30 ]; do
        pm list packages >/dev/null 2>&1 && break
        sleep 2; i=$(( i + 1 ))
    done

    log_msg "debloat: applying DEBLOAT_PACKAGES at boot"
    /data/adb/riti-debloat apply >> "$LOG" 2>&1
    : > "$DEBLOAT_DONE" 2>/dev/null
    log_msg "debloat: boot pass complete"
}

# ---------------------------------------------------------------------------
# Reboot helpers
# ---------------------------------------------------------------------------
do_reboot() {
    log_msg "REBOOT: $1"
    sync
    svc power reboot "$1" 2>/dev/null || reboot 2>/dev/null || setprop sys.powerctl reboot 2>/dev/null
    sleep 60
}

daily_reboot_check() {
    [ "$DAILY_REBOOT" = "1" ] || return 0
    screen_on && return 0
    is_locked || return 0
    [ "$(uptime_s)" -ge "$REBOOT_MIN_UPTIME_SEC" ] 2>/dev/null || return 0

    day="$(date +%Y%m%d)"
    hh="$(date +%H)"; mm="$(date +%M)"
    wh="$(printf '%02d' "$DAILY_REBOOT_HOUR" 2>/dev/null || echo 04)"
    wm="$(printf '%02d' "$DAILY_REBOOT_MINUTE" 2>/dev/null || echo 30)"
    last="$(cat "$LAST_DAILY" 2>/dev/null)"
    if [ "$hh" = "$wh" ] && [ "$mm" = "$wm" ] && [ "$last" != "$day" ]; then
        echo "$day" > "$LAST_DAILY"
        do_reboot "riti-harden-daily"
    fi
}

# ---------------------------------------------------------------------------
# Boot wait + single-instance guard
# ---------------------------------------------------------------------------
wait_boot_completed() {
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do sleep 2; done
    sleep 5
}

single_instance() {
    if [ -f "$PIDFILE" ]; then
        old="$(cat "$PIDFILE" 2>/dev/null)"
        if [ -n "$old" ] && [ -d "/proc/$old" ]; then
            log_msg "daemon already running (pid $old); exiting"
            exit 0
        fi
    fi
    echo "$$" > "$PIDFILE" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------
main_loop() {
    last_usb=""
    unlock_seen=0
    last_active=0
    armed_at=0

    while true; do
        maybe_reload_conf
        threshold=$(( AUTO_REBOOT_AFTER_LOCKED_MIN * 60 ))
        now="$(uptime_s)"

        if screen_on && ! is_locked; then
            active=1; last_active="$now"; unlock_seen=1; armed_at=0
            desired="$USB_UNLOCKED_FUNCTIONS"
        else
            active=0
            desired="none"
        fi

        # USB lockdown
        if [ "$USB_LOCKDOWN" = "1" ]; then
            if [ "$desired" != "$last_usb" ]; then
                if [ "$desired" = "none" ]; then usb_data_off; else usb_data_on "$desired"; fi
                last_usb="$desired"
                log_msg "usb -> $desired (active=$active)"
            fi
        fi

        # AFU -> BFU auto-reboot
        if [ "$active" = "0" ] && [ "$unlock_seen" = "1" ] \
           && [ "$AUTO_REBOOT_AFTER_LOCKED_MIN" -gt 0 ] 2>/dev/null \
           && [ "$now" -ge "$REBOOT_MIN_UPTIME_SEC" ] 2>/dev/null; then
            if [ $(( now - last_active )) -ge "$threshold" ]; then
                if ! screen_on && is_locked; then
                    if [ "$armed_at" = "0" ]; then armed_at="$now"; log_msg "AFU timeout reached; arming reboot"; fi
                    sleep 10
                    if ! screen_on && is_locked; then
                        do_reboot "riti-harden-afu"
                    else
                        armed_at=0
                    fi
                fi
            fi
        fi

        daily_reboot_check
        sleep 3
    done
}

wait_boot_completed
single_instance
if [ ! -f "$CONF" ] && [ -f "$DEFAULT_CONF" ]; then
    cp "$DEFAULT_CONF" "$CONF" 2>/dev/null && chmod 600 "$CONF" 2>/dev/null
fi
load_conf
CONF_MTIME="$(stat -c %Y "$CONF" 2>/dev/null || echo 0)"
log_msg "service started (riti-harden v0.5.0)"
apply_basic_settings
run_boot_debloat &
main_loop
