#!/usr/bin/env bash
#
# Installs the power, lid and session configuration for a homelab core
# server. Targets a stock Ubuntu 26.04 LTS Desktop running systemd,
# GNOME, GDM3 and power-profiles-daemon. Re-running is safe.
#
# The script writes to the filesystem and does not start, stop or restart
# any running unit. Restarting systemd-logind to load its drop-in ends the
# active graphical session, so a reboot applies the configuration instead.
# Run verify.sh afterwards to confirm the result.
#
# Usage:
#   sudo ./install.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/files"

[ "$(id -u)" -eq 0 ] || { echo "Run as root: sudo $0" >&2; exit 1; }
[ -d "$SRC_DIR" ] || { echo "files/ payload not found next to installer" >&2; exit 1; }

. "$SCRIPT_DIR/lib/common.sh"

echo "==> Installing required packages (acpid, power-profiles-daemon, dconf-cli)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq acpid power-profiles-daemon dconf-cli

echo "==> Deploying configuration payload"
while read -r mode path; do
    [ -n "$mode" ] || continue
    install -D -m "$mode" "$SRC_DIR/$path" "/$path"
done < <(payload_manifest)

echo "==> Ensuring dconf profiles reference the system databases"
# Stock Ubuntu ships no /etc/dconf/profile/user, because the built-in
# default consults the user database alone. Create the profile when it is
# absent, and otherwise add the system database to the existing one.
if [ ! -f /etc/dconf/profile/user ]; then
    printf 'user-db:user\nsystem-db:local\n' > /etc/dconf/profile/user
elif ! grep -qx 'system-db:local' /etc/dconf/profile/user; then
    echo 'system-db:local' >> /etc/dconf/profile/user
fi
# The greeter reads its settings from a separate profile.
if [ ! -f /etc/dconf/profile/gdm ]; then
    printf 'user-db:user\nsystem-db:gdm\nfile-db:/usr/share/gdm/greeter-dconf-defaults\n' \
        > /etc/dconf/profile/gdm
elif ! grep -qx 'system-db:gdm' /etc/dconf/profile/gdm; then
    echo 'system-db:gdm' >> /etc/dconf/profile/gdm
fi
echo "==> Compiling the dconf databases"
dconf update

# UPower defaults its critical-battery action to HybridSleep, which is an
# automatic path into suspend. PowerOff shuts the host down cleanly
# instead of suspending it on a flat battery.
echo "==> Setting UPower critical-battery action to PowerOff"
if [ -f /etc/UPower/UPower.conf ]; then
    sed -i 's/^CriticalPowerAction=.*/CriticalPowerAction=PowerOff/' /etc/UPower/UPower.conf
fi

# --no-reload limits each call to writing the .wants/ symlink, leaving the
# running system manager untouched.
echo "==> Enabling services at boot"
systemctl enable --no-reload acpid.service
systemctl enable --no-reload power-profiles-daemon.service
systemctl enable --no-reload homelab-power-management.service

# ---------------------------------------------------------------------------

section "==> Verifying the deployment"

pkg_installed() {
    [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = "install ok installed" ]
}
for pkg in acpid power-profiles-daemon dconf-cli; do
    check "package $pkg installed" pkg_installed "$pkg"
done

while read -r mode path; do
    [ -n "$mode" ] || continue
    if ! cmp -s "$SRC_DIR/$path" "/$path"; then
        fail "/$path deployed"
    elif [ "$(stat -c '%a' "/$path")" != "${mode#0}" ]; then
        fail "/$path mode is $(stat -c '%a' "/$path"), want ${mode#0}"
    else
        pass "/$path"
    fi
done < <(payload_manifest)

check "dconf profile 'user' references system-db:local" \
    grep -qx 'system-db:local' /etc/dconf/profile/user
check "dconf profile 'gdm' references system-db:gdm" \
    grep -qx 'system-db:gdm' /etc/dconf/profile/gdm

for key in $GNOME_SLEEP_KEYS; do
    check_eq "GNOME session: ${key##*/}" "$GNOME_SLEEP_VALUE" "$(dconf_db_read local "$key")"
    check_eq "GDM greeter:   ${key##*/}" "$GNOME_SLEEP_VALUE" "$(dconf_db_read gdm "$key")"
done

if [ -f /etc/UPower/UPower.conf ]; then
    check "UPower critical-battery action is PowerOff" \
        grep -qx 'CriticalPowerAction=PowerOff' /etc/UPower/UPower.conf
fi

for unit in acpid.service power-profiles-daemon.service homelab-power-management.service; do
    check_eq "$unit enabled at boot" "enabled" "$(systemctl is-enabled "$unit" 2>/dev/null)"
done

# Explicit user requests must keep working, so this module never changes
# the sleep targets. A masked target is reported and left alone, because
# whoever masked it owns that decision.
for t in sleep.target suspend.target hibernate.target \
         hybrid-sleep.target suspend-then-hibernate.target; do
    [ "$(systemctl is-enabled "$t" 2>/dev/null)" = "masked" ] &&
        warn "$t is masked outside this module: user-requested sleep will not work"
done

summary "Install complete" || exit 1

cat <<'NEXT'

The configuration is on disk. The running daemons still hold their
previous settings, so reboot to apply it and then confirm the result:

  sudo reboot
  ./scripts/verify.sh
NEXT
