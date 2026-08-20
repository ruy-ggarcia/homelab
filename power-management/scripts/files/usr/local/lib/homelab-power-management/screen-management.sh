#!/usr/bin/env bash
#
# Handles ACPI lid events. acpid invokes this script through the rule at
# /etc/acpi/events/homelab-power-management.
#
# Closing the lid locks every active user session and powers down the
# internal panel and its backlight. CPU, services and running jobs are
# left untouched. Opening the lid restores the previous backlight level.
#
# The lid state comes from /proc/acpi/button/lid/*/state rather than from
# the acpid event string, whose wording varies across firmware. Driving
# the backlight through sysfs keeps the handler independent of the
# compositor, so it behaves the same in a Wayland or X11 session, at the
# GDM greeter and on a virtual console.

set -u

RUNDIR=/run/homelab
mkdir -p "$RUNDIR"

#######################################
# Writes a message to the system log.
# Arguments:
#   Message text.
#######################################
log() { logger -t homelab-screen -- "$*"; }

#######################################
# Reads the lid state reported by the kernel.
# Outputs:
#   Writes "open", "closed" or "unknown" to stdout.
#######################################
lid_state() {
    local f
    for f in /proc/acpi/button/lid/*/state; do
        [ -r "$f" ] || continue
        awk '{ print tolower($2) }' "$f"
        return 0
    done
    echo "unknown"
}

#######################################
# Saves the current brightness of every backlight device and powers the
# panels down.
# Globals:
#   RUNDIR
#######################################
panel_off() {
    local bl name
    for bl in /sys/class/backlight/*; do
        [ -e "$bl/brightness" ] || continue
        name=${bl##*/}
        # Save the level only once, so a repeated close event does not
        # overwrite the saved value with 0.
        if [ ! -f "$RUNDIR/brightness.$name" ]; then
            cat "$bl/brightness" > "$RUNDIR/brightness.$name" 2>/dev/null || true
        fi
        echo 0 > "$bl/brightness" 2>/dev/null || true
        # FB_BLANK_POWERDOWN. Drivers that support it cut power to the
        # panel itself, not only to the backlight LED.
        if [ -w "$bl/bl_power" ]; then
            echo 4 > "$bl/bl_power" 2>/dev/null || true
        fi
    done
}

#######################################
# Powers the panels back up and restores the saved brightness.
# Globals:
#   RUNDIR
#######################################
panel_on() {
    local bl name saved max
    for bl in /sys/class/backlight/*; do
        [ -e "$bl/brightness" ] || continue
        name=${bl##*/}
        if [ -w "$bl/bl_power" ]; then
            echo 0 > "$bl/bl_power" 2>/dev/null || true
        fi
        if [ -f "$RUNDIR/brightness.$name" ]; then
            saved=$(cat "$RUNDIR/brightness.$name")
            rm -f "$RUNDIR/brightness.$name"
        else
            # No saved level, such as on the first open after boot.
            max=$(cat "$bl/max_brightness" 2>/dev/null || echo 100)
            saved=$(( max * 60 / 100 ))
        fi
        echo "$saved" > "$bl/brightness" 2>/dev/null || true
    done
}

case "$(lid_state)" in
    closed)
        log "lid closed: locking all sessions and powering down panel"
        loginctl lock-sessions || log "warning: loginctl lock-sessions failed"
        panel_off
        ;;
    open)
        log "lid opened: restoring panel"
        panel_on
        ;;
    *)
        log "lid event received but kernel state is unknown; no action"
        ;;
esac

exit 0
