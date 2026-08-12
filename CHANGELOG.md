# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.2] - 2026-08-12

### Fixed

- **`services/nextcloud-acl-corrector.sh` and
  `services/nextcloud-permission-corrector.sh` were not executable in the
  repository** (mode `644`). `install.sh` installs both with `install -m
  0755`, so deployed installations were never affected; a checkout run
  directly (`./services/nextcloud-acl-corrector.sh`) failed with
  `Permission denied` instead. Both now ship as `755`, matching the other
  three scripts in `services/` and `maintenance/`.

## [0.1.1] - 2026-08-09

Maintenance release. No runtime behaviour changes: the daemons, the audit,
the maintenance score and every `NC_*` variable work exactly as in v0.1.0.
What changed is the machinery around them — two checks that looked green
without checking anything.

### Fixed

- **The `systemd-validate` CI job could never fail.** It ran
  `systemd-analyze verify --no-pager "$unit" || true`. That `|| true` was
  not gratuitous: `verify` always exits non-zero when the binaries named in
  `ExecStart=` are absent, and on a runner they always are — all three
  `.service` files exit 1 for that reason alone. But swallowing the exit
  code swallowed every *other* finding with it. Verified by injecting a
  typo: `NoNewPrivilegess=` produces `Unknown key name … ignoring` and
  exit 1, and the old job reported success anyway. The job now stubs each
  `Exec*` path with an empty executable before verifying, so the check is
  sharp for unknown directives, unknown sections and malformed units. It
  also runs from inside `systemd/` so that
  `nextcloud-acl-audit.timer` resolves its
  `Requires=nextcloud-acl-audit.service` against the repository.

  Known limit, documented in the job itself: `verify` checks grammar, not
  semantics. A bad *value* on a valid key (`Restart=alwaysss`) still passes
  with exit 0 and no output. Changing a directive's value is not covered by
  CI and has to be read against `man systemd.service` / `man systemd.timer`.

- **Release notes were built from commit messages and came out empty.**
  `release.yml` used `generate_release_notes: true`, and this repository's
  history consists of bare `vX.Y.Z` commit subjects. The result is on the
  v0.1.0 release page: a body of 88 characters
  (`**Full Changelog**: …/commits/v0.1.0`) standing in for a 60-line
  changelog section. The workflow now cuts the matching `CHANGELOG.md`
  section with `sed` and passes it as `body_path`; a tag with no changelog
  section fails the workflow instead of publishing an empty release. The
  v0.1.0 release itself is left untouched — history is not repolished.

### Changed

- **`.gitignore` covers the AI-assistant workspace** (`.claude/`,
  `CLAUDE.md`) and the `release-notes.md` scratch file the release workflow
  writes. Without the first entry, local tooling notes would have been
  published with the next release.

## [0.1.0] - 2026-05-14

Initial public preview release. The API and configuration surface are
still subject to change before v1.0.0; expect refinements based on early
user feedback. Production-tested in a private deployment since October
2025.

### Added

- Initial public release.
- `services/nextcloud-acl-corrector.sh` — event-driven inotify daemon that
  restores `mask::rwx` on newly-created files, fixing the
  `nextcloud/server#32934` "files appear but cannot be accessed" bug
  without manual intervention.
- `services/nextcloud-permission-corrector.sh` — event-driven inotify
  daemon that corrects ownership (`<user>:<user>` → `<user>:www-data`)
  and POSIX bits (`600` → `664`, `700` → `775`) on files written by
  external tools (Samba, rsync, NFS).
- `services/nextcloud-acl-audit.sh` — defence-in-depth full-directory
  audit, scheduled by systemd timer (default: daily 03:00). Catches the
  edge cases the event-driven daemons miss (downtime, bulk imports,
  inotify queue overflows beyond the rescan window).
- `services/nextcloud-compose-wrapper.sh` — `docker compose` wrapper that
  injects secrets at runtime. Two backends: `env` (mode-600 .env file)
  and `vaultwarden` (Bitwarden-compatible `bw` CLI).
- `maintenance/nextcloud-maintenance.sh` — 100-point health assessment
  across 13 categories (container health, DB connectivity, Redis,
  ownership/ACL, auto-fixer services, DB optimisation, storage, cache,
  security, cron, network, metrics). Exit code reflects HEALTHY (0),
  DEGRADED (1), CRITICAL (2). DB credentials are resolved from
  Nextcloud's own `occ config:system:get` (works across official,
  linuxserver.io, and custom images) with `NC_DB_USER` /
  `NC_DB_PASSWORD` / `NC_DB_NAME` overrides. Supports MariaDB, MySQL,
  and PostgreSQL container images; uses `MYSQL_PWD` / `PGPASSWORD` to
  pass credentials safely.
- `lib/nextcloud-permissions.sh` — shared library with six
  check/fix functions used by every service. Resolves target ownership
  from `NC_TARGET_OWNER`/`NC_TARGET_GROUP` env vars, falling back to the
  UID 1000 user. Accepts any UID combined with the target group as
  correct ownership (multi-user setups).
- `systemd/` units — service files for both inotify daemons, plus a
  `service`+`timer` pair for the audit. All units use
  `EnvironmentFile=/etc/nextcloud-automation-toolkit/.env`,
  `StateDirectory=`, and the systemd security hardening triplet
  (`NoNewPrivileges`, `ProtectSystem=strict`, `PrivateTmp`).
- `.env.example` — every configuration variable with inline comments,
  grouped by component.
- `install.sh` — system-wide installer (`/usr/local/bin`,
  `/usr/local/lib`, `/etc/systemd/system`, `/etc/nextcloud-automation-toolkit`),
  prerequisite check, idempotent.
- Documentation: `docs/SETUP.md`, `docs/ARCHITECTURE.md`,
  `docs/PROMETHEUS_METRICS.md`, `docs/TROUBLESHOOTING.md`.
- 22 Prometheus textfile-collector metrics with suggested alert rules in
  `docs/PROMETHEUS_METRICS.md`.
- GitHub Actions CI: ShellCheck + Bash syntax validation on every push
  and pull request.
- Community files: `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md`,
  `LICENSE` (MIT).

[Unreleased]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.2...HEAD
[0.1.2]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/fidpa/nextcloud-automation-toolkit/releases/tag/v0.1.0
