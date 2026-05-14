# Troubleshooting

A symptom-first reference. Each section starts with what you see, then
gives the root cause and the fix.

---

## "Files appear in Nextcloud but show as inaccessible"

**Symptom:** A user (or a Samba share) drops a file into the data
directory, Nextcloud's filesystem scan picks it up, but every download
attempt returns a permission error. `occ files:scan` succeeds.

**Likely cause:** ACL mask is `mask::---`. This happens with Samba on
ext4/xfs filesystems mounted with `acl`, and with some `rsync`
invocations. ACL **entries** for `www-data` are correct, but the
**mask** clamps them to zero, blocking access.

**Verify:**

```bash
getfacl /var/lib/nextcloud/data/admin/files/Documents/example.pdf | grep '^mask'
# Expected:  mask::rwx
# Broken:    mask::---
```

**Fix:** This is exactly what `services/nextcloud-acl-corrector.sh` is
for. If it's running and *new* files still show the broken mask:

1. Check the daemon is actually watching:
   `systemctl status nextcloud-acl-corrector`
2. Check `journalctl -u nextcloud-acl-corrector -n 50` for recent events.
3. Check `NEXTCLOUD_DATA_DIR` in `/etc/nextcloud-automation-toolkit/.env`
   actually points at the directory the file was written to (this is the
   most common configuration error — Docker bind-mount paths vs. the
   path inside the container are different).

For the immediate file:

```bash
sudo setfacl -m m::rwx /path/to/file
```

For a full re-sweep:

```bash
sudo /usr/local/bin/nextcloud-acl-audit.sh
```

---

## "ACL corrector starts but immediately exits"

**Symptom:** `systemctl start nextcloud-acl-corrector` succeeds, then
`systemctl status` shows it failed within a second. Journal shows
"Watched directory does not exist".

**Cause:** `NEXTCLOUD_DATA_DIR` either doesn't exist or is unset.

**Fix:**

```bash
grep ^NEXTCLOUD_DATA_DIR /etc/nextcloud-automation-toolkit/.env
ls -ld "$(grep ^NEXTCLOUD_DATA_DIR /etc/nextcloud-automation-toolkit/.env | cut -d= -f2)"
```

If the path inside Docker is `/var/www/html/data` but on the host it's
`/srv/nextcloud/data`, set the **host** path in `.env`. The daemon
operates from the host's filesystem view, not the container's.

---

## "inotify queue overflow"

**Symptom:** Daemon log entries like:

```
[WARN] inotify queue overflow! Rescanning recent files...
```

…and `nextcloud_acl_fixer_queue_overflows_total` keeps climbing.

**Cause:** The kernel's per-user inotify watch limit is too low for your
data directory. Default is 8192 on many distros; large Nextcloud
deployments easily exceed this.

**Fix:** Raise the watch limit. 524288 (512K) is a sane upper bound:

```bash
echo "fs.inotify.max_user_watches=524288" | sudo tee /etc/sysctl.d/40-inotify.conf
sudo sysctl --system

sudo systemctl restart nextcloud-acl-corrector nextcloud-permission-corrector
```

Verify the new value:

```bash
sysctl fs.inotify.max_user_watches
```

The daemon also has a built-in recovery path: on overflow it rescans
files modified in the last `NC_BATCH_WINDOW` seconds. So an occasional
overflow doesn't lose data — but if the counter climbs continuously,
your watch limit is the bottleneck.

---

## "Permission corrector changes ownership repeatedly"

**Symptom:** Every external write produces a fix line in the log:

```
Fixed ownership: /path/to/file → admin:www-data
```

…immediately after each write. This is **expected** when the writing
tool (Samba, rsync) cannot itself set the correct group. It's not a
bug — it's the daemon doing its job.

If you'd rather fix it at the source, configure the writing tool:

- **Samba:** set `force group = www-data` and `inherit acls = yes` in
  the share definition. The toolkit then has nothing to do for new
  writes from that share.
- **rsync:** use `--chown=<user>:www-data` and `--chmod=Du=rwx,Dg=rwxs,Do=rx,Fu=rw,Fg=rw,Fo=r`.

These optimisations are nice but not required — the daemon is
designed to be the safety net for all the cases you can't fix at the
source.

---

## "Audit reports issues every day"

**Symptom:** `nextcloud-acl-audit.timer` runs at 03:00 and consistently
finds and fixes a non-zero number of files.

**Cause:** The event-driven daemon is missing events. Most common
reasons:

1. **The daemon was down for some period** — check
   `journalctl -u nextcloud-acl-corrector --since "1 day ago" | grep -E "(Stopped|Started)"`.
   Restarts are normal; long gaps are not.

2. **inotify watches don't cover the whole subtree** — the daemon uses
   `inotifywait -r`, but inotify recursion only fires on directories
   that existed when monitoring started. If a new top-level directory
   is created, the daemon should pick it up via `create,moved_to`
   events; if it doesn't, file the issue with the create-event log line.

3. **The audit covers a path the daemon doesn't watch** — check
   `NEXTCLOUD_DATA_DIR` is the same in `.env` for both the daemon and
   any custom invocation of the audit.

The audit is the **safety net** — it's supposed to find zero in steady
state. Non-zero is a signal worth acting on.

---

## "Maintenance script: DB size shows 'unknown'"

**Symptom:** Section 7 of `nextcloud-maintenance.sh` prints
`Database Size: unknown` even though the DB container is running.

**Cause:** The script reads DB credentials from
`docker exec <app> php occ config:system:get dbuser/dbpassword/dbname`.
This fails if:

- The Nextcloud app container is unhealthy.
- `occ` is wrapped by an entrypoint that requires extra flags.
- The DB image's client binary (`mariadb`, `mysql`, or `psql`) is
  missing — rare for official images, possible for custom builds.

**Fix:** Set the credentials explicitly in
`/etc/nextcloud-automation-toolkit/.env`:

```bash
NC_DB_USER=nextcloud
NC_DB_PASSWORD=<value of dbpassword in nextcloud/config/config.php>
NC_DB_NAME=nextcloud
NC_DB_TYPE=mysql   # or "mariadb" or "postgres"
```

You can read the right values from inside the app container:

```bash
docker exec nextcloud cat /var/www/html/config/config.php | grep -E "dbuser|dbname|dbpassword"
```

If the DB image is unusual (no `mariadb`, `mysql`, or `psql` binary on
PATH), the size lookup is not critical — every other section of the
health check still works.

---

## "Maintenance script: container not found"

**Symptom:**

```
ERROR: nextcloud container not found
```

**Cause:** `NC_CONTAINER_*` values in `.env` don't match your actual
docker-compose service names.

**Fix:**

```bash
docker ps --format '{{.Names}}'
```

…and update `NC_CONTAINER_APP`, `NC_CONTAINER_DB`, `NC_CONTAINER_REDIS`,
`NC_CONTAINER_ACL`, `NC_CONTAINER_PERM` accordingly.

If you don't run containers for ACL/permission correction (because the
toolkit runs natively on the host), you can leave those variables
pointing at non-existent names — the maintenance script will simply
report them as missing in the Auto-Fixer section without failing.

---

## "Compose wrapper: 'NC_ENV_FILE not set'"

**Cause:** `NC_SECRETS_BACKEND=env` requires `NC_ENV_FILE` to point at
a file. Make sure both are set in your `.env`:

```bash
NC_SECRETS_BACKEND=env
NC_ENV_FILE=/etc/nextcloud-automation-toolkit/nextcloud-secrets.env
```

And the file must exist with mode 600 or 400:

```bash
sudo install -m 600 -o root -g root /dev/null /etc/nextcloud-automation-toolkit/nextcloud-secrets.env
sudo $EDITOR /etc/nextcloud-automation-toolkit/nextcloud-secrets.env
```

---

## "Compose wrapper: 'Failed to unlock Vaultwarden'"

**Cause:** `NC_SECRETS_BACKEND=vaultwarden` needs:

1. `bw` CLI installed (`npm install -g @bitwarden/cli`)
2. A logged-in session: `bw login`
3. The master password available in the env var named by
   `NC_BW_MASTER_PASSWORD_VAR` (default `NC_BW_MASTER_PASSWORD`)

Export it before calling the wrapper:

```bash
export NC_BW_MASTER_PASSWORD='your-master-password'
sudo -E /usr/local/bin/nextcloud-compose-wrapper.sh up -d
```

Or stash it in a `chmod 600` file and source before invocation. Never
keep it in the env file the wrapper itself reads — that defeats the
point of using a secret manager.

---

## "Metrics files don't appear in Prometheus"

**Symptom:** The `.prom` files exist in
`/var/lib/node_exporter/textfile_collector/` but Prometheus doesn't
expose them.

**Cause:** `node_exporter` isn't running with the textfile collector,
or the directory is different.

**Fix:** Check the `node_exporter` command line:

```bash
ps auxf | grep node_exporter
```

It must include `--collector.textfile.directory=/var/lib/node_exporter/textfile_collector`
(or your custom path, in which case set `NC_METRICS_DIR` to match).

---

## "Logs are too quiet" / "Logs are too noisy"

The daemons log INFO, WARN, and ERROR by default. DEBUG lines for every
inotify event are gated behind `NC_LOG_DEBUG=true` — useful for tracking
why a specific event didn't trigger a fix. Set it temporarily:

```bash
sudo systemctl set-environment NC_LOG_DEBUG=true
sudo systemctl restart nextcloud-acl-corrector
# … reproduce the issue, capture logs …
sudo systemctl unset-environment NC_LOG_DEBUG
sudo systemctl restart nextcloud-acl-corrector
```

(Or edit `/etc/nextcloud-automation-toolkit/.env` and restart.)

---

## Reset everything

If something is wedged and you just want to start fresh:

```bash
sudo systemctl stop nextcloud-acl-corrector nextcloud-permission-corrector nextcloud-acl-audit.timer
sudo rm -f /var/lib/node_exporter/textfile_collector/nextcloud_*.prom
sudo systemctl start nextcloud-acl-corrector nextcloud-permission-corrector nextcloud-acl-audit.timer
sudo /usr/local/bin/nextcloud-acl-audit.sh
```

This re-runs the startup scan on both daemons and the full audit, which
together cover every file in the data directory.
