#!/usr/bin/env bash
#
# Sets the system power profile from the number of interactive logind
# sessions: power-saver while none are open, balanced otherwise.
#
# An interactive session is a logind session of class 'user'. Local
# graphical logins, virtual-console logins and remote SSH logins all
# qualify; greeter, manager and background classes do not.
#
# The daemon reacts to SessionNew and SessionRemoved signals from
# org.freedesktop.login1 and reconciles periodically as a fallback for a
# missed signal or an out-of-band profile change.
#
# Environment:
#   PROFILE_ACTIVE      Profile for one or more sessions. Default balanced.
#   PROFILE_IDLE        Profile for zero sessions. Default power-saver.
#   RECONCILE_SECONDS   Reconcile interval in seconds. Default 60.

set -u

PROFILE_ACTIVE=${PROFILE_ACTIVE:-balanced}
PROFILE_IDLE=${PROFILE_IDLE:-power-saver}
RECONCILE_SECONDS=${RECONCILE_SECONDS:-60}

#######################################
# Writes a message to the journal.
# Arguments:
#   Message text.
# Outputs:
#   Writes the message to stdout, which systemd captures.
#######################################
log() { echo "$*"; }

#######################################
# Counts interactive logind sessions.
# Outputs:
#   Writes the count to stdout.
#######################################
interactive_sessions() {
    local count=0 id class state
    for id in $(loginctl list-sessions --no-legend 2>/dev/null | awk '{ print $1 }'); do
        class=$(loginctl show-session "$id" --property=Class --value 2>/dev/null) || continue
        state=$(loginctl show-session "$id" --property=State --value 2>/dev/null) || continue
        [ "$class" = "user" ] || continue
        [ "$state" = "closing" ] && continue
        count=$((count + 1))
    done
    echo "$count"
}

#######################################
# Selects the profile for the current session count and applies it if it
# differs from the active one.
# Globals:
#   PROFILE_ACTIVE
#   PROFILE_IDLE
# Outputs:
#   Logs the transition, or a diagnostic if the profile cannot be set.
#######################################
apply() {
    local n want have
    n=$(interactive_sessions)
    if [ "$n" -gt 0 ]; then want=$PROFILE_ACTIVE; else want=$PROFILE_IDLE; fi
    have=$(powerprofilesctl get 2>/dev/null || echo "")
    if [ "$have" != "$want" ]; then
        if powerprofilesctl set "$want" 2>/dev/null; then
            log "sessions=$n: profile '$have' -> '$want'"
        else
            log "sessions=$n: failed to set profile '$want' (power-profiles-daemon down?)"
        fi
    fi
}

apply

# Read blocks until a signal arrives or the reconcile interval elapses. A
# read failure above 128 is the timeout; anything else means the monitor
# stream ended, which systemd handles by restarting the unit.
while :; do
    rc=0
    IFS= read -t "$RECONCILE_SECONDS" -r line || rc=$?
    if [ "$rc" -eq 0 ]; then
        case "$line" in
            *SessionNew*|*SessionRemoved*)
                # Give logind time to settle the session list.
                sleep 0.5
                apply
                ;;
        esac
    elif [ "$rc" -gt 128 ]; then
        apply
    else
        log "D-Bus monitor stream closed; exiting for restart"
        exit 1
    fi
done < <(gdbus monitor --system \
                       --dest org.freedesktop.login1 \
                       --object-path /org/freedesktop/login1)
