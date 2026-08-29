# Nextcloud Automation Toolkit

![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
![CI](https://github.com/fidpa/nextcloud-automation-toolkit/actions/workflows/lint.yml/badge.svg)
![Bash](https://img.shields.io/badge/Bash-4.0%2B-blue?logo=gnu-bash)
![Ubuntu](https://img.shields.io/badge/Ubuntu-22.04%2B-orange?logo=ubuntu)
![Nextcloud](https://img.shields.io/badge/Nextcloud-25%2B-0082C9?logo=nextcloud)

**Event-driven Nextcloud automation: POSIX permissions, ACL masks, and
100-point health scoring. Two inotify daemons, one daily audit, no Ansible,
no polling cron jobs.**

Nextcloud with external storage (Samba, rsync, NFS, custom imports) has
two recurring foot-guns:

1. **Files arrive with the wrong owner/permissions.** External tools
   write as `<user>:<user>` with mode `600`; the Nextcloud container
   needs `<user>:www-data` with mode `664`/`775`.

2. **POSIX ACL mask is `mask::---`.** The mask caps the named ACL
   entries and `group::`, so a `user:www-data:rwx` entry reads back as
   `#effective:---` and access is refused. `user::` and `other::` are not
   capped, which is why the owner still gets through and the problem looks
   like a Nextcloud bug rather than a permission one.
   [nextcloud/server#32934](https://github.com/nextcloud/server/issues/32934)
   has been open for years without an automated fix.

This toolkit corrects both without an operator in the loop.

```
External writer (Samba/rsync) → file appears in NEXTCLOUD_DATA_DIR
                              ↓  inotify create/moved_to event
nextcloud-permission-corrector → chown <user>:www-data, chmod 664
nextcloud-acl-corrector        → setfacl -m m::rwx
                              ↓
Nextcloud opens the file: ✓
```

A daily systemd-timer audit (`nextcloud-acl-audit`) sweeps the entire
data directory at 03:00 as a defence-in-depth safety net, and
`nextcloud-maintenance` runs 13 checks, scoring eight of them out of
100 points.

---

## Features

- **Event-driven, not cron-polled.** Two inotify daemons watch
  `create` and `moved_to`. Queued fixes are flushed on the next event once
  `NC_BATCH_WINDOW` seconds (default 3) have passed since the previous
  flush, so a burst of writes costs one pass instead of one pass per file.
- **POSIX permission and ownership auto-correction** for Samba/rsync
  writes, plus **ACL mask correction**, the part no other tool in the
  comparison below automates.
- **Daily defence-in-depth audit** as a systemd timer, with `--dry-run`
  to see what it would change.
- **100-point health scoring** over 13 checks; eight carry points
  (containers 20, DB 15, permissions 15, storage 10, security 10, cron 10,
  network 10, auto-fixers 10), the other five report without scoring.
- **22 Prometheus metrics** written atomically to node_exporter's
  textfile collector: 9 from the ACL corrector, 8 from the permission
  corrector, 5 from the audit.
- **Compose secrets stay out of the compose file.** The wrapper reads
  them from a mode-600 `.env` (it refuses anything looser) or from
  Vaultwarden / Bitwarden CLI and passes them through the environment.
- **Multi-user friendly.** `check_ownership()` accepts any UID as long as
  the group matches the target group, so a shared upload directory is not
  rewritten to UID 1000 on every event.
- **systemd-hardened.** `ProtectSystem=strict`, `ProtectHome`,
  `PrivateTmp`, `NoNewPrivileges`, `RestrictSUIDSGID`,
  `ProtectKernelTunables`, `ProtectControlGroups`, `StateDirectory` with
  mode 0750.
- **One shared library** (`lib/nextcloud-permissions.sh`): three checks,
  three fixes, no dependencies beyond coreutils and `acl`.

---

## Known limitations

- **The batch window has a tail.** A flush happens when the *next* event
  arrives after the window has elapsed; there is no timer that fires on
  its own. If writing stops right after a file is queued, that file waits
  for the next event, for the `NC_INOTIFY_TIMEOUT` restart (default
  3600 s), or for service shutdown. The daily audit exists because of
  this, and a busy directory rarely feels it.
- **No latency numbers are published here.** Nothing in the repo measures
  end-to-end latency, so the README does not claim a figure. What it does
  claim is the mechanism above, which you can read in
  `services/nextcloud-acl-corrector.sh`.
- **The daemons run as root.** They `chown` files they do not own, so
  there is no unprivileged mode. Point `NEXTCLOUD_DATA_DIR` only at
  directories you control; see [SECURITY.md](SECURITY.md) for the full
  threat model.
- **The maintenance script assumes Docker Compose.** It reaches into
  containers with `docker exec` and reads config through `occ`. A bare
  metal or snap Nextcloud gets no score from it; the two correctors and
  the audit do not care how Nextcloud is deployed.
- **One data directory per host.** Every script reads a single
  `NEXTCLOUD_DATA_DIR`. Multiple instances mean multiple unit files with
  separate `EnvironmentFile=` paths.
- **CI lints, it does not run anything.** The workflow is ShellCheck,
  `bash -n`, and `systemd-analyze verify`; there is no test suite and no
  distribution matrix. The badges above name the target platform, not a
  tested one. Nothing is Debian-specific beyond the `www-data` default
  and the GID 33 fallback, so other systemd distributions should work,
  but that is an expectation rather than a result.

---

## Comparison with existing OSS

| Project | inotify | Permission Fix | ACL Mask Fix | Health Scoring | Prometheus | Secrets backend |
|---|---|---|---|---|---|---|
| [nextcloud-inotifyscan](https://github.com/Blaok/nextcloud-inotifyscan) | ✓ | only `occ scan` | no | no | no | no |
| [nextcloud-inotify](https://github.com/klemens-u/nextcloud-inotify) | ✓ | only `occ scan` | no | no | no | no |
| [aheimsbakk/fix-permissions.sh](https://github.com/aheimsbakk/nextcloud/blob/master/fix-permissions.sh) | no | ✓ (manual) | no | no | no | no |
| [xperimental/nextcloud-exporter](https://github.com/xperimental/nextcloud-exporter) | no | no | no | serverinfo only | ✓ | no |
| **nextcloud-automation-toolkit** | ✓ | ✓ | ✓ | 13 checks, 8 scored | ✓ 22 metrics | env / Vaultwarden |

Those four are a complement, not competition. `nextcloud-inotifyscan` and
friends trigger `occ files:scan` so Nextcloud *knows* a file exists; this
toolkit makes the file readable once Nextcloud knows about it. The two
halves run side by side, and the exporter's `serverinfo` metrics say
nothing about the filesystem, which is where both foot-guns live.

---

## Quick Start

```bash
# 1. Install
git clone https://github.com/fidpa/nextcloud-automation-toolkit
cd nextcloud-automation-toolkit
sudo ./install.sh

# 2. Configure
sudo $EDITOR /etc/nextcloud-automation-toolkit/.env
#   → set NEXTCLOUD_DATA_DIR

# 3. Try a dry run
sudo /usr/local/bin/nextcloud-acl-audit.sh --dry-run

# 4. Enable services
sudo systemctl enable --now nextcloud-acl-corrector.service
sudo systemctl enable --now nextcloud-permission-corrector.service
sudo systemctl enable --now nextcloud-acl-audit.timer

# 5. Verify
systemctl status nextcloud-acl-corrector
sudo /usr/local/bin/nextcloud-maintenance.sh
```

Full instructions: [docs/SETUP.md](docs/SETUP.md).

---

## CLI Reference

`install.sh --help`:

```
Usage: sudo ./install.sh [OPTIONS]

Install Nextcloud Automation Toolkit system-wide.

OPTIONS:
    --prefix DIR     Install root (default: /usr/local)
    --no-systemd     Skip systemd unit installation
    --help, -h       Show this help

PATHS (with default prefix /usr/local):
    /usr/local/bin/                                Scripts
    /usr/local/lib/nextcloud-automation-toolkit/   Shared library
    /etc/systemd/system/                           systemd units
    /etc/nextcloud-automation-toolkit/.env         Configuration
```

`nextcloud-acl-audit.sh --help`:

```
Usage: nextcloud-acl-audit.sh [--dry-run] [--quiet]

Defense-in-depth ACL audit for Nextcloud data directory.

Options:
  --dry-run    Report issues without fixing them
  --quiet      Suppress info logs (warnings/errors only)
  --help, -h   Show this help

Environment:
  NEXTCLOUD_DATA_DIR  Directory to audit (required)
  NC_METRICS_DIR      Prometheus metrics dir (default: /var/lib/node_exporter/textfile_collector)
```

The two correctors and `nextcloud-maintenance.sh` take no arguments; they
are configured entirely through the environment file.

---

## Repository Layout

```
nextcloud-automation-toolkit/
├── services/
│   ├── nextcloud-acl-corrector.sh         # inotify daemon, ACL mask
│   ├── nextcloud-permission-corrector.sh  # inotify daemon, ownership + POSIX
│   ├── nextcloud-acl-audit.sh             # daily defence-in-depth audit
│   └── nextcloud-compose-wrapper.sh       # docker-compose with secret injection
├── maintenance/
│   └── nextcloud-maintenance.sh           # 100-point health check
├── lib/
│   └── nextcloud-permissions.sh           # shared library (6 functions)
├── systemd/
│   ├── nextcloud-acl-corrector.service
│   ├── nextcloud-permission-corrector.service
│   ├── nextcloud-acl-audit.service
│   └── nextcloud-acl-audit.timer
├── docs/
│   ├── SETUP.md
│   ├── ARCHITECTURE.md
│   ├── PROMETHEUS_METRICS.md
│   └── TROUBLESHOOTING.md
├── .env.example
├── install.sh
├── CHANGELOG.md
├── CONTRIBUTING.md
├── SECURITY.md
└── .github/workflows/
```

---

## Requirements

- Linux with **systemd**
- **Bash 4.0+** (the daemons keep their pending fixes in an associative array)
- **`inotify-tools`** (`inotifywait`)
- **`acl`** (`setfacl`, `getfacl`)
- **`coreutils`** (`stat`, `chown`, `chmod`)
- **`jq`** (parses `occ status` JSON in the maintenance script)
- **Docker** and a Docker-Compose-based Nextcloud, for the maintenance script only

Optional:

- **`node_exporter`** with textfile collector, for the Prometheus metrics
- **`bw` CLI**, only for the Vaultwarden secrets backend

```bash
sudo apt-get install inotify-tools acl jq
```

---

## Configuration

Every script reads from `/etc/nextcloud-automation-toolkit/.env`. The only
required value is `NEXTCLOUD_DATA_DIR`; everything else has a default in
the code. [`.env.example`](.env.example) lists every variable with its
default and an inline comment, and is the reference for this section
rather than a table repeated here.

---

## Documentation

| Document                                         | Purpose                                              |
|--------------------------------------------------|------------------------------------------------------|
| [docs/SETUP.md](docs/SETUP.md)                   | Install, configure, enable                           |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)     | How the 5 scripts cooperate                          |
| [docs/PROMETHEUS_METRICS.md](docs/PROMETHEUS_METRICS.md) | All 22 metrics + alert rules                  |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Symptom-first reference                           |
| [SECURITY.md](SECURITY.md)                       | Threat model and reporting                           |
| [CHANGELOG.md](CHANGELOG.md)                     | What changed, per release                            |

---

## License

MIT, see [LICENSE](LICENSE).

---

## Author

Marc Allgeier ([@fidpa](https://github.com/fidpa))

---

## Contributing

Issues and pull requests welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).
For security reports, see [SECURITY.md](SECURITY.md).

---

## See also

- [bash-production-toolkit](https://github.com/fidpa/bash-production-toolkit), production Bash libraries
- [linux-monitoring-templates](https://github.com/fidpa/linux-monitoring-templates), systemd + Prometheus templates
