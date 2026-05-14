# Setup Guide

This guide installs the **Nextcloud Automation Toolkit** on a single host
running Docker Compose-based Nextcloud with external storage exposed via
Samba, rsync, or any other tool that creates files outside the Nextcloud
PHP process.

---

## 1. Prerequisites

The host needs:

- Linux with **systemd** (Ubuntu 22.04+, Debian 12+, RHEL/Fedora are fine)
- **Bash 4.0+**
- **`inotify-tools`** (provides `inotifywait`)
- **`acl`** (provides `setfacl`, `getfacl`)
- **`coreutils`** (`stat`, `chown`, `chmod`) — present by default
- **`jq`** (parses `occ status` JSON in `nextcloud-maintenance.sh`)

Install once:

```bash
sudo apt-get install -y inotify-tools acl jq
```

Nextcloud itself runs in Docker; the toolkit talks to it via `docker exec`
in the maintenance script and via the filesystem in the inotify daemons.

Optionally, for Prometheus integration:

- **`node_exporter`** with `--collector.textfile.directory=/var/lib/node_exporter/textfile_collector`

---

## 2. Install

```bash
git clone https://github.com/fidpa/nextcloud-automation-toolkit
cd nextcloud-automation-toolkit

sudo ./install.sh
```

The installer copies:

| Source                          | Target                                                    |
|---------------------------------|-----------------------------------------------------------|
| `lib/nextcloud-permissions.sh`  | `/usr/local/lib/nextcloud-automation-toolkit/`            |
| `services/*.sh`, `maintenance/*.sh` | `/usr/local/bin/`                                     |
| `systemd/*.{service,timer}`     | `/etc/systemd/system/`                                    |
| `.env.example`                  | `/etc/nextcloud-automation-toolkit/.env` (only if missing)|

Run `sudo ./install.sh --no-systemd` if you prefer to handle units yourself,
or `--prefix /opt` to install under a different prefix.

---

## 3. Configure

Edit `/etc/nextcloud-automation-toolkit/.env`. The only **required** value is:

```bash
NEXTCLOUD_DATA_DIR=/var/lib/nextcloud/data
```

Set this to the directory that backs your Nextcloud data volume on the host.
For docker-compose this is whatever you mounted as `/var/www/html/data`
inside the `nextcloud` container.

Common values to adjust:

```bash
# Whoever the host-side files should belong to (must exist as a system user)
NC_TARGET_OWNER=admin
NC_TARGET_GROUP=www-data

# Container names (match your docker-compose service names)
NC_CONTAINER_APP=nextcloud
NC_CONTAINER_DB=nextcloud-mariadb
NC_CONTAINER_REDIS=nextcloud-redis
```

See [.env.example](../.env.example) for every variable with comments.

> **Note — systemd `ReadWritePaths`**
>
> The shipped units run under `ProtectSystem=strict`, which mounts the
> entire filesystem read-only inside the service namespace. The default
> writable path is `/var/lib/nextcloud/data`. **If your
> `NEXTCLOUD_DATA_DIR` points elsewhere**, add a drop-in **before**
> enabling the services:
>
> ```bash
> sudo systemctl edit nextcloud-acl-corrector
> # In the editor that appears:
> #   [Service]
> #   ReadWritePaths=/your/data/dir
> ```
>
> Repeat for `nextcloud-permission-corrector` and
> `nextcloud-acl-audit`. Without this, `setfacl`/`chmod`/`chown` calls
> fail with "Read-only file system".

---

## 4. Enable the services

```bash
# inotify daemons — start immediately
sudo systemctl enable --now nextcloud-acl-corrector.service
sudo systemctl enable --now nextcloud-permission-corrector.service

# Daily audit timer (03:00 by default)
sudo systemctl enable --now nextcloud-acl-audit.timer
```

Verify:

```bash
systemctl status nextcloud-acl-corrector
journalctl -u nextcloud-acl-corrector -n 50 --no-pager
```

The first start runs a full startup scan of `NEXTCLOUD_DATA_DIR`. For a few
thousand files this takes 1–5 seconds; for a few hundred thousand it can run
a few minutes — the scan throttle (`NC_INITIAL_SCAN_BATCH`,
`NC_INITIAL_SCAN_DELAY_MS`) keeps the load manageable.

---

## 5. Trying it out before committing

```bash
# Dry-run the audit (no changes, just a report)
sudo /usr/local/bin/nextcloud-acl-audit.sh --dry-run

# Run the maintenance health check
sudo /usr/local/bin/nextcloud-maintenance.sh
```

---

## 6. Inotify watch limits

If your data directory has hundreds of thousands of files, raise the kernel
inotify watch limit before starting the daemons:

```bash
# Temporary (until next reboot)
sudo sysctl fs.inotify.max_user_watches=524288

# Persistent
echo "fs.inotify.max_user_watches=524288" | sudo tee /etc/sysctl.d/40-inotify.conf
sudo sysctl --system
```

The daemons report queue overflows as the `..._queue_overflows_total`
Prometheus metric — if you see this counter climbing, raise the limit.

---

## 7. Prometheus integration (optional)

The daemons write `.prom` files into `/var/lib/node_exporter/textfile_collector/`
by default. If you run `node_exporter` with the textfile collector enabled,
metrics appear under their `nextcloud_*` names automatically — see
[PROMETHEUS_METRICS.md](PROMETHEUS_METRICS.md) for the full list.

If your textfile collector directory is somewhere else, set
`NC_METRICS_DIR` in `.env`.

---

## 8. Removing the toolkit

```bash
sudo systemctl disable --now nextcloud-acl-corrector.service
sudo systemctl disable --now nextcloud-permission-corrector.service
sudo systemctl disable --now nextcloud-acl-audit.timer

sudo rm /etc/systemd/system/nextcloud-{acl-corrector,permission-corrector,acl-audit}.{service,timer}
sudo rm /usr/local/bin/nextcloud-{acl-corrector,permission-corrector,acl-audit,compose-wrapper,maintenance}.sh
sudo rm -rf /usr/local/lib/nextcloud-automation-toolkit/
sudo rm -rf /etc/nextcloud-automation-toolkit/
sudo systemctl daemon-reload
```
