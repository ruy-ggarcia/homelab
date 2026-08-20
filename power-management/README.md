# Power management

Configures a stock Ubuntu 26.04 LTS Desktop laptop to stay available as a
homelab core server, running microservices and CI/CD workloads, without
making the GNOME desktop unusable or insecure.

## Installation

```
sudo ./scripts/install.sh
sudo reboot
./scripts/verify.sh
```

To remove it:

```
sudo ./scripts/uninstall.sh
sudo reboot
```

`install.sh` and `uninstall.sh` write to the filesystem and do not start,
stop or restart any running unit. Most of this configuration is read by
`systemd-logind`, and restarting logind to load it ends the active
graphical session. A reboot applies the change in both directions.

## Requirements

| # | Requirement | Mechanism |
|---|-------------|-----------|
| 1 | No automatic sleep, suspend or hibernate, while explicit user requests still take effect | Each automatic trigger is disabled at its source: logind idle and lid, GNOME idle, GDM greeter idle, and the UPower critical-battery action. The systemd sleep units are left unchanged |
| 2 | Closing the lid locks graphical sessions | acpid lid rule calling `loginctl lock-sessions` |
| 3 | Closing the lid powers down the panel without affecting compute | Kernel sysfs backlight: `brightness=0` and `bl_power=4` (`FB_BLANK_POWERDOWN`) |
| 4 | Zero sessions selects power-saver, one or more selects balanced | Daemon driven by logind D-Bus signals, applying profiles through `powerprofilesctl` |

## Design

### Automatic sleep triggers

The design rule is to disable each trigger and leave the mechanism
intact. `sleep.target`, `suspend.target` and the rest stay fully
functional, so `systemctl suspend`, `systemctl hibernate`, the GNOME
power menu and the suspend key all behave as they do by default. The
following automatic paths are disabled at their source:

1. **logind idle.** `IdleAction=ignore` stops logind from sleeping on
   system inactivity.
2. **logind lid switch.** `HandleLidSwitch*=ignore` stops the chassis
   event from requesting sleep. A lid close is a chassis event, not a
   request to suspend, and acpid handles it instead.
3. **GNOME session idle.** `sleep-inactive-ac-type` and
   `sleep-inactive-battery-type` are set to `'nothing'` in the `local`
   system database. Locks prevent users from re-enabling automatic sleep
   in Settings; suspending from the power menu remains available.
4. **GDM greeter idle.** The same keys are set in the `gdm` database. The
   greeter runs its own gnome-settings-daemon, which by default suspends
   the host after roughly 20 minutes of idle while nobody is logged in.
5. **UPower critical battery.** The default action is `HybridSleep`. The
   installer sets `CriticalPowerAction=PowerOff` in
   `/etc/UPower/UPower.conf`, so a drained battery shuts the host down
   cleanly rather than suspending it.

This module creates, updates and removes only state carrying its own
name, plus the documented UPower and dconf profile edits. If a sleep
target is found masked, the installer reports that explicit sleep
requests are blocked and leaves the target unchanged, because whoever
masked it owns that decision.

### Lid handling

Because logind ignores the lid, acpid is the sole owner of lid policy.
`screen-management.sh`:

- Reads the lid state from `/proc/acpi/button/lid/*/state`. The acpid
  event string varies across firmware; the kernel state file does not.
- On close, calls `loginctl lock-sessions`, which locks every session
  through the logind `Lock` signal. This covers GNOME on both Wayland and
  X11, and is a no-op for SSH and TTY sessions. It then saves the current
  brightness under `/run/homelab/` and writes `brightness=0` and
  `bl_power=4` to every device in `/sys/class/backlight/`. The sysfs path
  is independent of the compositor, so it applies equally in a session,
  at the greeter and on a virtual console. GNOME additionally disables
  the internal output when it observes the lid close.
- On open, restores `bl_power=0` and the saved brightness. When no level
  was saved, it uses 60% of the device maximum.
- Changes nothing else. CPU governor, services and running jobs are
  untouched, so builds keep every core.

### Session-aware power profiles

`homelab-power-management.service` runs a daemon that:

- Counts logind sessions of class `user` that are not in state `closing`.
  This includes local graphical logins, virtual consoles and remote SSH
  logins, and excludes the greeter along with manager and background
  scopes.
- Applies `power-saver` at zero sessions and `balanced` at one or more,
  through `powerprofilesctl`.
- Reacts to the `SessionNew` and `SessionRemoved` signals on
  `org.freedesktop.login1`, reconciles every 60 seconds as a fallback,
  and restarts automatically under systemd.

Set `PROFILE_ACTIVE` or `PROFILE_IDLE` in the unit environment to change
the two profiles.

An unattended host with no open sessions runs in `power-saver`, which
throttles CI builds. To raise the profile for the duration of a job, use
a profile hold, which releases when the job exits:

```
powerprofilesctl launch -p performance -r "CI build" -- make -j"$(nproc)"
```

## Verification

Each script reports every check it runs and exits non-zero when one
fails.

`install.sh` and `uninstall.sh` check what is observable at the time they
run: each payload file against its source in `files/`, byte for byte and
with the expected mode; the dconf profiles referencing the system
databases; the effective value of each idle-suspend key in the compiled
`local` and `gdm` databases; the UPower critical-battery action; and
which units are enabled at boot. `install.sh` also warns, without
failing, when a sleep target is masked outside this module.

`verify.sh` checks the running system after the reboot. It changes
nothing and needs no elevated privileges.

| Group | Checks |
|-------|--------|
| Automatic sleep triggers | `IdleAction` and the three `HandleLidSwitch*` properties read `ignore` from logind over D-Bus; both idle-suspend keys resolve to `'nothing'` in the `local` and `gdm` databases; the UPower critical action is `PowerOff` |
| Explicit user requests | None of `sleep`, `suspend`, `hibernate`, `hybrid-sleep` or `suspend-then-hibernate.target` is masked |
| Lid handling | acpid is running, its event rule is installed, `screen-management.sh` is executable, and the kernel exposes both a lid state file and a backlight device |
| Session-aware power profiles | power-profiles-daemon and `homelab-power-management` are both running, and the active profile matches the current session count, honoring any `PROFILE_ACTIVE` or `PROFILE_IDLE` override |

Two behaviors need physical interaction and are outside the scope of
`verify.sh`: closing the lid to confirm that sessions lock and the panel
powers down, and requesting a suspend to confirm that it still takes
effect.

## Layout

```
README.md
scripts/
├── install.sh, uninstall.sh                   # deploy or remove, then self-check
├── verify.sh                                  # check the running system
├── lib/common.sh                              # payload manifest and check helpers
└── files/                                     # mirrors its destination paths from /
    ├── etc/systemd/logind.conf.d/90-homelab-power-management.conf # lid and idle
    ├── etc/systemd/system/homelab-power-management.service         # profile daemon
    ├── etc/acpi/events/homelab-power-management                    # acpid lid rule
    ├── etc/dconf/db/local.d/90-homelab-power-management (+ locks/) # user sessions
    ├── etc/dconf/db/gdm.d/90-homelab-power-management              # GDM greeter
    └── usr/local/lib/homelab-power-management/{screen-management.sh,profile-management.sh}
```

Ordered fragments carry the `90-` prefix. systemd `*.conf.d` drop-ins and
dconf `db.d` directories both apply files in lexical order, with later
files overriding earlier ones per key. Distribution fragments
conventionally occupy the 00 to 50 range, so `90-` takes precedence. The
acpid rule and the systemd unit are unnumbered because those directories
have no ordering semantics; the dconf lock file carries the prefix for
consistency only.

The installer adds three packages: `acpid`, which stock Ubuntu Desktop
does not ship because logind handles ACPI by default, and
`power-profiles-daemon` and `dconf-cli`, which are normally present
already.
