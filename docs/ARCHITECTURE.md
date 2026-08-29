# Architecture

The toolkit is five independent scripts plus one shared library. None of
them talks to another directly — they cooperate by acting on the same
filesystem and by writing complementary Prometheus metrics.

---

## Component Map

```
                    ┌──────────────────────────────────────┐
                    │      External writers (Samba,        │
                    │      rsync, manual cp, ...)          │
                    └────────────────┬─────────────────────┘
                                     │
                                     ▼  files appear in NEXTCLOUD_DATA_DIR
                    ┌──────────────────────────────────────┐
                    │      NEXTCLOUD_DATA_DIR              │
                    │      (e.g. /var/lib/nextcloud/data)  │
                    └────┬──────────────────┬──────────────┘
                         │                  │
              inotify    │                  │  inotify
              CREATE     │                  │  CREATE
                         ▼                  ▼
              ┌──────────────────┐   ┌──────────────────┐
              │ nextcloud-       │   │ nextcloud-acl-   │
              │ permission-      │   │ corrector        │
              │ corrector        │   │ (mask::---  →    │
              │ (ownership +     │   │  mask::rwx)      │
              │  POSIX bits)     │   │                  │
              └────────┬─────────┘   └────────┬─────────┘
                       │                       │
                       │                       │
                       │   ┌───────────────────┴────────────────┐
                       │   │ nextcloud-acl-audit (systemd timer)│
                       │   │ Daily full-directory safety net    │
                       │   └────────────────────┬───────────────┘
                       │                        │
                       └────────┬───────────────┘
                                ▼
                     ┌──────────────────────────┐
                     │ Prometheus textfile      │
                     │ collector (22 metrics)   │
                     └──────────┬───────────────┘
                                │
                                ▼
                     ┌──────────────────────────┐
                     │ nextcloud-maintenance    │
                     │ 100-point health score   │
                     │ (reads metrics + Docker) │
                     └──────────────────────────┘

                     ┌──────────────────────────┐
                     │ nextcloud-compose-       │
                     │ wrapper                  │
                     │ secrets → docker compose │
                     └──────────────────────────┘
```

---

## Why three scripts for one job

Nextcloud's "files appear but can't be accessed" problem has three distinct
failure modes, each best addressed by a different mechanism:

| Failure mode                    | Fix                                | Tool                                  |
|---------------------------------|------------------------------------|---------------------------------------|
| Wrong owner/group on write      | `chown <user>:www-data`            | `nextcloud-permission-corrector.sh`   |
| Restrictive POSIX bits          | `chmod 664/775`                    | `nextcloud-permission-corrector.sh`   |
| `mask::---` blocks ACL entries  | `setfacl -m m::rwx`                | `nextcloud-acl-corrector.sh`          |
| Missed event during daemon down | full directory rescan              | `nextcloud-acl-audit.sh` (timer)      |

Splitting ownership and ACL handling keeps each daemon's hot loop tiny and
predictable. Each runs as its own systemd service, can be restarted
independently, and produces its own metrics.

---

## Event flow (inotify daemons)

1. **Startup scan** — when the daemon starts it walks the entire
   `NEXTCLOUD_DATA_DIR` in batches (`NC_INITIAL_SCAN_BATCH` files per batch,
   `NC_INITIAL_SCAN_DELAY_MS` ms between batches). Anything currently broken
   is fixed. This closes the gap for files created while the daemon was
   stopped.

2. **Event loop** — `inotifywait -m -r -e create,moved_to` streams events
   one line at a time. Events are pushed into a small batch buffer, which
   is flushed by the next incoming event once `NC_BATCH_WINDOW` seconds
   have passed since the previous flush. Batching avoids flapping when an
   external tool creates many files in quick succession. There is no
   timer behind this: with no further events, the buffer is flushed by
   the graceful restart below or on shutdown, which is what the daily
   audit covers.

3. **Graceful restart** — every `NC_INOTIFY_TIMEOUT` seconds (default 1h)
   `inotifywait` exits via its own `-t` timeout; the daemon restarts it.
   This prevents long-running stalls if the kernel inotify state goes
   weird, and keeps each `inotifywait` invocation short enough to be
   debugged in isolation.

4. **Overflow recovery** — if the kernel reports `Event queue overflow`,
   the daemon increments a counter and rescans files modified in the last
   `NC_BATCH_WINDOW` seconds. This is rare on modern kernels with
   `fs.inotify.max_user_watches` set sensibly.

---

## Why a daily audit on top

The inotify daemons cover almost every case but cannot cover three:

- **Daemon down for any reason** (restart, crash, deploy)
- **inotify queue overflow** beyond what the rescan window catches
- **Bulk imports from offline media** that arrive with full subtrees

`nextcloud-acl-audit.sh` walks the entire directory once a day. In steady
state it finds zero issues; if it ever reports `issues_found > 0` you have
evidence that the daemons missed something — exactly the kind of signal
you want before users notice.

---

## Library: `lib/nextcloud-permissions.sh`

The library provides six functions used by every daemon and the
maintenance script:

| Function           | Returns 0 if…                        |
|--------------------|--------------------------------------|
| `check_ownership`  | the path needs an ownership fix     |
| `check_permissions`| the path needs a POSIX permission fix|
| `check_acl_mask`   | the path needs an ACL mask fix      |
| `fix_ownership`    | `chown owner:group` succeeded       |
| `fix_permissions`  | `chmod` succeeded                    |
| `fix_acl_mask`     | `setfacl -m m::rwx` succeeded       |

Target ownership is resolved from `NC_TARGET_OWNER`/`NC_TARGET_GROUP` at
load time. If `NC_TARGET_OWNER` is unset, the library uses the UID 1000
user, which is the right default for single-user Linux installs.

`check_ownership` deliberately treats *any UID combined with the target
group* as correct — this lets multi-user setups (different humans writing
into the same Nextcloud) coexist without needing UID-specific rules.

---

## Compose wrapper: why plug a `bw` dependency

`nextcloud-compose-wrapper.sh` exists so that `docker-compose.yml` files
never need plaintext passwords. The wrapper supports two backends:

- **`env`** — sources a `chmod 600` `.env` file at runtime. Simple,
  no extra dependencies, but the file itself contains plaintext.

- **`vaultwarden`** — fetches each secret from a Vaultwarden / Bitwarden
  server using the `bw` CLI. Plaintext exists only in the wrapper's
  memory during the brief window between fetch and `docker compose` exec.

Choose the backend with `NC_SECRETS_BACKEND`. Both backends export the
same four environment variables — `NEXTCLOUD_ADMIN_PASSWORD`,
`NEXTCLOUD_DB_PASSWORD`, `NEXTCLOUD_DB_ROOT_PASSWORD`,
`NEXTCLOUD_REDIS_PASSWORD` — which your compose file then references with
plain `${VAR}` substitution.

---

## Maintenance script: scoring

The maintenance script collects state from four sources:

- `docker inspect` for container status (running/healthy)
- `docker exec … php occ` for Nextcloud's own view of itself
- the filesystem (ownership, permissions, ACL mask, disk usage)
- the Prometheus textfile metrics

It then assigns points to 8 categories totalling 100. The actual rubric is
in `maintenance/nextcloud-maintenance.sh` and documented inline in each
section — adjusting the weights is intentionally easy because each
category is independent. The exit code is `0` (HEALTHY ≥90), `1`
(DEGRADED 70–89), or `2` (CRITICAL <70), which makes it useful as a
periodic health probe.
