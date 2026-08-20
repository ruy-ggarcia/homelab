#!/usr/bin/env bash
#
# Removes everything install.sh deployed and restores the default Ubuntu
# sleep behavior. The acpid, power-profiles-daemon and dconf-cli packages
# stay installed.
#
# As in install.sh, the script only writes to the filesystem. A reboot
# applies the rollback.
#
# Usage:
#   sudo ./uninstall.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo $0" >&2; exit 1; }

. "$SCRIPT_DIR/lib/common.sh"

# Disable first: systemctl needs the unit file to resolve its [Install]
# section, and the next step removes that file.
echo "==> Disabling the session power daemon at boot"
systemctl disable --no-reload homelab-power-management.service 2>/dev/null || true

echo "==> Removing deployed files"
while read -r _ path; do
    [ -n "$path" ] || continue
    rm -f "/$path"
done < <(payload_manifest)
rm -rf /usr/local/lib/homelab-power-management

echo "==> Restoring UPower critical-battery default (HybridSleep)"
if [ -f /etc/UPower/UPower.conf ]; then
    sed -i 's/^CriticalPowerAction=.*/CriticalPowerAction=HybridSleep/' /etc/UPower/UPower.conf
fi

echo "==> Recompiling the dconf databases"
dconf update

# ---------------------------------------------------------------------------

section "==> Verifying the removal"

while read -r _ path; do
    [ -n "$path" ] || continue
    check "/$path removed" test ! -e "/$path"
done < <(payload_manifest)
check "/usr/local/lib/homelab-power-management removed" \
    test ! -e /usr/local/lib/homelab-power-management

check_not "homelab-power-management.service no longer enabled" \
    "enabled" "$(systemctl is-enabled homelab-power-management.service 2>/dev/null)"

for key in $GNOME_SLEEP_KEYS; do
    check_eq "GNOME session override cleared: ${key##*/}" "" "$(dconf_db_read local "$key")"
    check_eq "GDM greeter override cleared:   ${key##*/}" "" "$(dconf_db_read gdm "$key")"
done

if [ -f /etc/UPower/UPower.conf ]; then
    check "UPower critical-battery action restored to HybridSleep" \
        grep -qx 'CriticalPowerAction=HybridSleep' /etc/UPower/UPower.conf
fi

summary "Removal complete" || exit 1

cat <<'NEXT'

The files are gone, but logind and acpid still hold this module's settings
and its daemon is still running. Reboot to restore the default behavior:

  sudo reboot

/etc/dconf/profile/user and /etc/dconf/profile/gdm remain in place, since
they may carry unrelated configuration. Remove their 'system-db:' lines
manually if nothing else depends on them.
NEXT
