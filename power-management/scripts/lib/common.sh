# Definitions and helpers shared by this module's scripts.
#
# Source this file; it is not executable. It provides the payload
# manifest, the dconf keys this module writes, a reader for system dconf
# databases, and the check reporting used by install, uninstall and
# verify.

#######################################
# Lists the files this module deploys, one per line, as "<mode> <path>".
# Each path is relative to both files/ and /, so it names the source and
# the destination at once.
#
# Ordered fragments carry the 90- prefix. systemd drop-in directories and
# dconf db.d directories both apply files in lexical order, and vendor
# fragments conventionally occupy 00 through 50, so 90- takes precedence.
# Outputs:
#   Writes the manifest to stdout.
#######################################
payload_manifest() {
    cat <<'MANIFEST'
0644 etc/systemd/logind.conf.d/90-homelab-power-management.conf
0644 etc/acpi/events/homelab-power-management
0644 etc/dconf/db/local.d/90-homelab-power-management
0644 etc/dconf/db/local.d/locks/90-homelab-power-management
0644 etc/dconf/db/gdm.d/90-homelab-power-management
0644 etc/systemd/system/homelab-power-management.service
0755 usr/local/lib/homelab-power-management/screen-management.sh
0755 usr/local/lib/homelab-power-management/profile-management.sh
MANIFEST
}

# GNOME idle-suspend keys this module overrides, and the value it sets.
GNOME_SLEEP_KEYS="
/org/gnome/settings-daemon/plugins/power/sleep-inactive-ac-type
/org/gnome/settings-daemon/plugins/power/sleep-inactive-battery-type
"
GNOME_SLEEP_VALUE="'nothing'"

#######################################
# Reads the effective value of a key from a system dconf database.
#
# The read goes through a temporary profile naming only the requested
# database, which keeps the caller's user database out of the result and
# removes the need for a session bus. The function therefore works under
# sudo and over SSH.
# Arguments:
#   $1: Database name, such as local or gdm.
#   $2: Absolute key path.
# Outputs:
#   Writes the value to stdout, empty if the key is unset.
# Returns:
#   0 on success, non-zero if no temporary file could be created.
#######################################
dconf_db_read() {
    local profile value
    profile=$(mktemp) || return 1
    printf 'system-db:%s\n' "$1" > "$profile"
    value=$(DCONF_PROFILE="$profile" dconf read "$2" 2>/dev/null)
    rm -f "$profile"
    printf '%s\n' "$value"
}

# Color is used only when stdout is a terminal.
if [ -t 1 ]; then
    _C_OK=$'\033[32m'; _C_BAD=$'\033[31m'; _C_WARN=$'\033[33m'; _C_OFF=$'\033[0m'
else
    _C_OK=''; _C_BAD=''; _C_WARN=''; _C_OFF=''
fi

CHECKS_PASSED=0
CHECKS_FAILED=0

#######################################
# Prints a section heading.
# Arguments:
#   $1: Heading text.
#######################################
section() { printf '\n%s\n' "$1"; }

#######################################
# Records a passing check.
# Globals:
#   CHECKS_PASSED
# Arguments:
#   $1: Check description.
#######################################
pass() { printf '  %s✓%s %s\n' "$_C_OK"  "$_C_OFF" "$1"; CHECKS_PASSED=$((CHECKS_PASSED + 1)); }

#######################################
# Records a failing check.
# Globals:
#   CHECKS_FAILED
# Arguments:
#   $1: Check description.
#######################################
fail() { printf '  %s✗%s %s\n' "$_C_BAD" "$_C_OFF" "$1"; CHECKS_FAILED=$((CHECKS_FAILED + 1)); }

#######################################
# Reports a condition this module does not own and must not change. A
# warning never affects the tally or the exit status.
# Arguments:
#   $1: Warning text.
#######################################
warn() { printf '  %s!%s %s\n' "$_C_WARN" "$_C_OFF" "$1"; }

#######################################
# Runs a command and records whether it succeeded.
# Arguments:
#   $1: Check description.
#   $@: Command and its arguments. Output is discarded.
#######################################
check() {
    local desc=$1; shift
    if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi
}

#######################################
# Records whether a value matches the expected one.
# Arguments:
#   $1: Check description.
#   $2: Expected value.
#   $3: Observed value.
#######################################
check_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 — got ${3:-<unset>}, want ${2:-<unset>}"; fi
}

#######################################
# Records whether a value differs from an unwanted one.
# Arguments:
#   $1: Check description.
#   $2: Unwanted value.
#   $3: Observed value.
#######################################
check_not() {
    if [ "$2" != "$3" ]; then pass "$1"; else fail "$1 — is $3"; fi
}

#######################################
# Prints the tally of recorded checks.
# Globals:
#   CHECKS_PASSED
#   CHECKS_FAILED
# Arguments:
#   $1: Headline shown when every check passed.
# Outputs:
#   Writes the tally to stdout, or to stderr if any check failed.
# Returns:
#   0 if every check passed, 1 otherwise.
#######################################
summary() {
    printf '\n'
    if [ "$CHECKS_FAILED" -eq 0 ]; then
        printf '%s — %d checks passed.\n' "$1" "$CHECKS_PASSED"
        return 0
    fi
    printf '%s%d of %d checks FAILED.%s\n' \
        "$_C_BAD" "$CHECKS_FAILED" "$((CHECKS_PASSED + CHECKS_FAILED))" "$_C_OFF" >&2
    return 1
}
