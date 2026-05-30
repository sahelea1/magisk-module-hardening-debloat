#!/system/bin/sh
# Intentionally minimal. All logic runs in service.sh (late_start) so that a
# bug here can never block boot or decryption. Nothing to do at post-fs-data.
exit 0
