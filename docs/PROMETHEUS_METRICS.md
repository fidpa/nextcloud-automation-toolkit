# Prometheus Metrics

All three runtime components write a `.prom` file into
`$NC_METRICS_DIR` (default `/var/lib/node_exporter/textfile_collector`)
using `node_exporter`'s textfile-collector format. Each write is atomic
(`mktemp` + `mv`), so partial reads never happen.

---

## Files written

| File                                            | Written by                              |
|-------------------------------------------------|-----------------------------------------|
| `nextcloud_acl_corrector.prom`                  | `services/nextcloud-acl-corrector.sh`   |
| `nextcloud_permission_corrector.prom`           | `services/nextcloud-permission-corrector.sh` |
| `nextcloud_acl_audit.prom`                      | `services/nextcloud-acl-audit.sh` (timer)|

---

## ACL Corrector (9 metrics)

| Metric                                                | Type    | Description                                            |
|-------------------------------------------------------|---------|--------------------------------------------------------|
| `nextcloud_acl_fixes_total`                           | counter | Total ACL mask fixes applied since last service start |
| `nextcloud_acl_fixer_errors_total`                    | counter | `setfacl` calls that failed                            |
| `nextcloud_acl_fixer_skipped_total`                   | counter | Events for files that already had a correct mask       |
| `nextcloud_acl_fixer_events_processed_total`          | counter | Raw inotify events seen                                |
| `nextcloud_acl_fixer_queue_overflows_total`           | counter | `Event queue overflow` messages — raise inotify limit |
| `nextcloud_acl_fixer_running`                         | gauge   | `1` while service is running, `0` after clean stop     |
| `nextcloud_acl_fixer_uptime_seconds`                  | gauge   | Seconds since service start                            |
| `nextcloud_acl_fixer_last_fix_timestamp`              | gauge   | Unix timestamp of the last successful fix              |
| `nextcloud_acl_fixer_startup_scan_files_total`        | gauge   | Files visited during the most recent startup scan      |

---

## Permission Corrector (8 metrics)

| Metric                                                | Type    | Description                                            |
|-------------------------------------------------------|---------|--------------------------------------------------------|
| `nextcloud_permission_fixes_total`                    | counter | Total ownership + POSIX fixes applied                  |
| `nextcloud_permission_fixer_errors_total`             | counter | `chown`/`chmod` calls that failed                      |
| `nextcloud_permission_fixer_skipped_total`            | counter | Events for paths already in the correct state          |
| `nextcloud_permission_fixer_events_processed_total`   | counter | Raw inotify events seen                                |
| `nextcloud_permission_fixer_queue_overflows_total`    | counter | `Event queue overflow` messages                        |
| `nextcloud_permission_fixer_running`                  | gauge   | Service running flag                                   |
| `nextcloud_permission_fixer_uptime_seconds`           | gauge   | Seconds since service start                            |
| `nextcloud_permission_fixer_last_fix_timestamp`       | gauge   | Unix timestamp of the last successful fix              |

---

## ACL Audit (5 metrics)

Written once per timer run, then read-only until the next run.

| Metric                                            | Type    | Description                                            |
|---------------------------------------------------|---------|--------------------------------------------------------|
| `nextcloud_acl_audit_total_files`                 | gauge   | Files scanned in the most recent audit                 |
| `nextcloud_acl_audit_fixed_total`                 | gauge   | ACL masks corrected in the most recent audit           |
| `nextcloud_acl_audit_errors_total`                | gauge   | `setfacl` errors in the most recent audit              |
| `nextcloud_acl_audit_duration_seconds`            | gauge   | Wall-clock duration of the most recent audit           |
| `nextcloud_acl_audit_last_run_timestamp`          | gauge   | Unix timestamp the audit finished                      |

---

## Suggested alerts

Drop these into your Prometheus / Alertmanager rules:

```yaml
groups:
- name: nextcloud-automation-toolkit
  rules:

  # ACL corrector daemon stopped
  - alert: NextcloudAclCorrectorDown
    expr: nextcloud_acl_fixer_running == 0
    for: 5m
    labels: { severity: critical }
    annotations:
      summary: "ACL corrector daemon is not running"

  # Permission corrector daemon stopped
  - alert: NextcloudPermissionCorrectorDown
    expr: nextcloud_permission_fixer_running == 0
    for: 5m
    labels: { severity: critical }
    annotations:
      summary: "Permission corrector daemon is not running"

  # inotify queue is overflowing — raise fs.inotify.max_user_watches
  - alert: NextcloudInotifyQueueOverflow
    expr: increase(nextcloud_acl_fixer_queue_overflows_total[1h]) > 0
       or increase(nextcloud_permission_fixer_queue_overflows_total[1h]) > 0
    for: 0m
    labels: { severity: warning }
    annotations:
      summary: "inotify queue overflowed — raise fs.inotify.max_user_watches"

  # The daily audit found ACL issues — the event-driven daemon missed something
  - alert: NextcloudAclAuditFoundIssues
    expr: nextcloud_acl_audit_fixed_total > 0
    for: 0m
    labels: { severity: warning }
    annotations:
      summary: "ACL audit fixed {{ $value }} files — event-driven daemon missed events"

  # Audit did not run in the last 36h (timer broken?)
  - alert: NextcloudAclAuditStale
    expr: time() - nextcloud_acl_audit_last_run_timestamp > 129600
    for: 5m
    labels: { severity: warning }
    annotations:
      summary: "ACL audit has not run for >36h — check timer"
```

---

## Grafana panel suggestions

- **Rate of fixes per second** —
  `rate(nextcloud_acl_fixes_total[5m])` /
  `rate(nextcloud_permission_fixes_total[5m])`. Useful to see external
  writers in action.

- **Time since last fix** —
  `time() - nextcloud_acl_fixer_last_fix_timestamp`. Steady or growing
  is normal; sudden drop to zero means something started writing again.

- **Audit health** —
  single-stat panel of `nextcloud_acl_audit_fixed_total`. In a healthy
  system this should read 0 every morning.

- **Queue overflows** —
  table of `increase(*_queue_overflows_total[24h])` — non-zero rows
  indicate hosts where inotify watches are exhausted.
