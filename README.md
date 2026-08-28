# Nextcloud Automation Toolkit

![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)
![CI](https://github.com/fidpa/nextcloud-automation-toolkit/actions/workflows/lint.yml/badge.svg)
![Bash](https://img.shields.io/badge/Bash-4.0%2B-blue?logo=gnu-bash)
![Ubuntu](https://img.shields.io/badge/Ubuntu-22.04%2B-orange?logo=ubuntu)
![Nextcloud](https://img.shields.io/badge/Nextcloud-25%2B-0082C9?logo=nextcloud)

**Event-driven Nextcloud automation: POSIX permissions, ACL masks, and
100-point health scoring — typically <1 s per event, no Ansible, no
polling cron jobs.**

Nextcloud with external storage (Samba, rsync, NFS, custom imports) has
two recurring foot-guns:

1. **Files arrive with the wrong owner/permissions.** External tools
   write as `<user>:<user>` with mode `600`; the Nextcloud container
   needs `<user>:www-data` with mode `664`/`775`.

2. **POSIX ACL mask is `mask::---`.** The mask caps the named ACL
   entries and `group::`, so a `user:www-data:rwx` entry reads back as
   `#effective:---` and access is refused. `user::` and `other::` are not
   capped, which is why the owner still gets through and the problem looks
   like a Nextcloud bug rather than a permission one —
   [nextcloud/server#32934](https://github.com/nextcloud/server/issues/32934)
   has been open for years without an automated fix.

This toolkit fixes both, automatically, the moment a file is created.

```
External writer (Samba/rsync) → file appears in NEXTCLOUD_DATA_DIR
                              ↓  inotify event (<100 ms)
nextcloud-permission-corrector → chown <user>:www-data, chmod 664
nextcloud-acl-corrector        → setfacl -m m::rwx
                              ↓
Nextcloud opens the file: ✓
```

A daily systemd-timer audit (`nextcloud-acl-audit`) sweeps the entire
data directory as a defence-in-depth safety net, and
`nextcloud-maintenance` runs 13 checks and scores eight of them, out of
100 points.

---

## Features

- **Event-driven, sub-second typical latency** — inotify daemons + a
  `NC_BATCH_WINDOW`-second batch window (default 3 s), not cron polling
- **The only tool in the comparison below that fixes `mask::---`**
  automatically
- **POSIX permission + ownership auto-correction** for Samba/rsync writes
- **Daily defence-in-depth audit** as a systemd timer
- **100-point health scoring** over 13 checks; eight carry points
  (containers 20, DB 15, permissions 15, storage 10, security 10, cron 10,
  network 10, auto-fixers 10), the other five report without scoring
- **22 Prometheus metrics** ready for Grafana
- **Zero plaintext compose secrets** — wrapper supports `.env` (mode 600)
  or Vaultwarden / Bitwarden CLI as backend
- **Multi-user friendly** — accepts any UID writing into the target
  group, not just UID 1000
- **systemd-hardened** — `ProtectSystem=strict`, `PrivateTmp`,
  `NoNewPrivileges`, `StateDirectory`
- **One shared library** (`lib/nextcloud-permissions.sh`) — six functions,
  zero hidden dependencies

---

## Comparison with existing OSS

| Project | inotify | Permission Fix | ACL Mask Fix | Health Scoring | Prometheus | Secrets backend |
|---|---|---|---|---|---|---|
| [nextcloud-inotifyscan](https://github.com/Blaok/nextcloud-inotifyscan) | ✓ | — (only `occ scan`) | — | — | — | — |
| [nextcloud-inotify](https://github.com/klemens-u/nextcloud-inotify) | ✓ | — (only `occ scan`) | — | — | — | — |
| [aheimsbakk/fix-permissions.sh](https://github.com/aheimsbakk/nextcloud/blob/master/fix-permissions.sh) | — | ✓ (manual) | — | — | — | — |
| [xperimental/nextcloud-exporter](https://github.com/xperimental/nextcloud-exporter) | — | — | — | serverinfo only | ✓ | — |
| **nextcloud-automation-toolkit** | ✓ | ✓ < 1 s | ✓ < 1 s | 13 checks, 8 scored | ✓ 22 metrics | env / Vaultwarden |

**Complement, not competitor:** `nextcloud-inotifyscan` and friends
trigger `occ files:scan` so Nextcloud *knows* a file exists. This toolkit
ensures Nextcloud *can read* the file once it knows about it. The two
solve different halves of the same problem and can run side by side.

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

## Repository Layout

```
nextcloud-automation-toolkit/
├── services/
│   ├── nextcloud-acl-corrector.sh         # inotify daemon — ACL mask
│   ├── nextcloud-permission-corrector.sh  # inotify daemon — ownership + POSIX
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
└── .github/workflows/lint.yml
```

---

## Requirements

- Linux with **systemd**
- **Bash 4.0+**
- **`inotify-tools`** (`inotifywait`)
- **`acl`** (`setfacl`, `getfacl`)
- **`coreutils`** (`stat`, `chown`, `chmod`)
- **`jq`** (parses `occ status` JSON in the maintenance script)
- **Docker** + a Docker-Compose-based Nextcloud (for the maintenance script)

Optional:

- **`node_exporter`** with textfile collector — for Prometheus metrics
- **`bw` CLI** — only if you use the Vaultwarden secrets backend

```bash
sudo apt-get install inotify-tools acl jq
```

---

## Configuration

Every script reads from `/etc/nextcloud-automation-toolkit/.env`. The only
required value is `NEXTCLOUD_DATA_DIR`. See
[`.env.example`](.env.example) for every variable with inline comments.

---

## Documentation

| Document                                         | Purpose                                              |
|--------------------------------------------------|------------------------------------------------------|
| [docs/SETUP.md](docs/SETUP.md)                   | Install, configure, enable                           |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)     | How the 5 scripts cooperate                          |
| [docs/PROMETHEUS_METRICS.md](docs/PROMETHEUS_METRICS.md) | All 22 metrics + alert rules                  |
| [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) | Symptom-first reference                           |

---

## License

MIT — see [LICENSE](LICENSE).

---

## Author

Marc Allgeier ([@fidpa](https://github.com/fidpa))

---

## Contributing

Issues and pull requests welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
For security reports, see [SECURITY.md](SECURITY.md).

---

## See also

- [bash-production-toolkit](https://github.com/fidpa/bash-production-toolkit) — production Bash libraries
- [linux-monitoring-templates](https://github.com/fidpa/linux-monitoring-templates) — systemd + Prometheus templates
