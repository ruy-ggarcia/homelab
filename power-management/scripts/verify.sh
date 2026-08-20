#!/usr/bin/env bash
#
# Checks that this module is in force on the running system. Run it after
# the reboot that applies install.sh.
#
# The script inspects logind over D-Bus, the compiled dconf databases,
# unit state and the active power profile. It changes nothing and needs no
# elevated privileges.
#
# Usage:
#   ./verify.sh
#
# Returns:
#   0 if every check passed, 1 otherwise.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SCRIPT_DIR/lib/common.sh"

UNIT=homelab-power-management.service

#######################################
# Reads a property of the logind manager over D-Bus.
# Arguments:
#   $1: Property name.
# Outputs:
#   Writes the unquoted value to stdout.
#######################################
logind_prop() {
    busctl get-property org.freedesktop.login1 /org/freedesktop/login1 \
        org.freedesktop.login1.Manager "$1" 2>/dev/null | sed 's/^s "//; s/"$//'
}

#######################################
# Counts interactive logind sessions, applying the same rule as the
# daemon: sessions of class 'user' that are not closing, which covers
# local graphical logins, virtual consoles and SSH.
# Outputs:
#   Writes the count to stdout.
#######################################
count_interactive_sessions() {
    local n=0 id class state
    for id in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{ print $1 }'); do
        class=$(loginctl show-session "$id" --property=Class --value 2>/dev/null) || continue
        state=$(loginctl show-session "$id" --property=State --value 2>/dev/null) || continue
        [ "$class" = "user" ] || continue
        [ "$state" = "closing" ] && continue
        n=$((n + 1))
    done
    printf '%s\n' "$n"
}

#######################################
# Reads a variable from the unit's Environment, which a deployment may
# override.
# Globals:
#   UNIT
# Arguments:
#   $1: Variable name.
#   $2: Value to use when the unit does not set it.
# Outputs:
#   Writes the resolved value to stdout.
#######################################
unit_env() {
    local v
    v=$(systemctl show "$UNIT" --property=Environment --value 2>/dev/null \
        | tr ' ' '\n' | sed -n "s/^$1=//p" | tail -1)
    printf '%s\n' "${v:-$2}"
}

#######################################
# Reports whether a glob matches at least one existing path.
# Arguments:
#   $1: Unquoted glob pattern.
# Returns:
#   0 if a path matches, 1 otherwise.
#######################################
has_glob() { local p; for p in $1; do [ -e "$p" ] && return 0; done; return 1; }

# --------------------------------------------------------------------------

section "Automatic sleep triggers"

check_eq "logind IdleAction"            "ignore" "$(logind_prop IdleAction)"
check_eq "logind HandleLidSwitch"       "ignore" "$(logind_prop HandleLidSwitch)"
check_eq "logind HandleLidSwitchDocked" "ignore" "$(logind_prop HandleLidSwitchDocked)"

# logind reports an empty string for HandleLidSwitchExternalPower when the
# key is unset, in which case the value is inherited from HandleLidSwitch.
LID_EXT=$(logind_prop HandleLidSwitchExternalPower)
[ -n "$LID_EXT" ] || LID_EXT=$(logind_prop HandleLidSwitch)
check_eq "logind HandleLidSwitchExternalPower" "ignore" "$LID_EXT"

for key in $GNOME_SLEEP_KEYS; do
    check_eq "GNOME session: ${key##*/}" "$GNOME_SLEEP_VALUE" "$(dconf_db_read local "$key")"
    check_eq "GDM greeter:   ${key##*/}" "$GNOME_SLEEP_VALUE" "$(dconf_db_read gdm "$key")"
done

check "UPower critical-battery action is PowerOff" \
    grep -qx 'CriticalPowerAction=PowerOff' /etc/UPower/UPower.conf

section "Explicit user requests"

for t in sleep.target suspend.target hibernate.target \
         hybrid-sleep.target suspend-then-hibernate.target; do
    check_not "$t is not masked" "masked" "$(systemctl is-enabled "$t" 2>/dev/null)"
done

section "Lid handling"

check_eq "acpid.service is running" "active" "$(systemctl is-active acpid.service 2>/dev/null)"
check "acpid event rule installed"  test -f /etc/acpi/events/homelab-power-management
check "screen-management.sh is executable" \
    test -x /usr/local/lib/homelab-power-management/screen-management.sh
check "kernel exposes a lid state file" has_glob '/proc/acpi/button/lid/*/state'
check "kernel exposes a backlight device" has_glob '/sys/class/backlight/*/brightness'

section "Session-aware power profiles"

check_eq "power-profiles-daemon.service is running" \
    "active" "$(systemctl is-active power-profiles-daemon.service 2>/dev/null)"
check_eq "$UNIT is running" "active" "$(systemctl is-active "$UNIT" 2>/dev/null)"

SESSIONS=$(count_interactive_sessions)
if [ "$SESSIONS" -gt 0 ]; then
    WANT=$(unit_env PROFILE_ACTIVE balanced)
else
    WANT=$(unit_env PROFILE_IDLE power-saver)
fi
check_eq "profile matches $SESSIONS interactive session(s)" \
    "$WANT" "$(powerprofilesctl get 2>/dev/null)"

# --------------------------------------------------------------------------

if summary "System verified"; then
    cat <<'DONE'

Two behaviors need physical interaction and are outside the scope of this
script: closing the lid to confirm that sessions lock and the panel powers
down, and requesting a suspend to confirm that it still takes effect.
DONE
else
    cat <<FAILED >&2

If install.sh has run and the machine has not been rebooted since, the
running daemons still hold their previous settings. Reboot and re-run.

When a unit is enabled but not running, the boot log reports the reason:

  journalctl -u $UNIT -b
FAILED
    exit 1
fi
