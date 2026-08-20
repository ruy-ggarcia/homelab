# Homelab

Reproducible configuration that turns a stock Ubuntu 26.04 LTS Desktop
laptop into a homelab core server while keeping the GNOME workstation
usable.

## Modules

| Module | Purpose |
|--------|---------|
| [`power-management/`](power-management/) | Disables automatic sleep, locks sessions and powers down the panel when the lid closes, and selects the power profile from the number of open sessions |

Each module installs independently:

```
sudo ./power-management/scripts/install.sh
```

## Layout

```
<module>/
├── README.md      # purpose, design and verification
└── scripts/
    ├── install.sh    # deploys the module; safe to re-run
    ├── uninstall.sh  # removes it
    ├── verify.sh     # checks the running system, where a reboot is needed
    └── files/        # payload, mirroring its destination paths from /
```

A payload path under `files/` is also its install path, so
`files/etc/acpi/events/example` installs to `/etc/acpi/events/example`.

Modules deploy drop-ins and additive files only. No file owned by a
distribution package is edited, so system upgrades do not conflict with
this configuration.

Every script reports each check it runs and exits non-zero when one
fails.
