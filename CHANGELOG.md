# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.5] - 2026-08-30: The README stops promising a latency nobody measured

A documentation release. Nothing in `services/`, `maintenance/`, `lib/`,
`systemd/` or `install.sh` changes behaviour; the only edits to those files are
the five `SCRIPT_VERSION` lines. What changes is what the README claims. It
advertised a per-event latency at four separate places, and no code in this
repository measures one. The batch mechanism it described is not the mechanism
the daemons implement, so the claim was not merely unsourced but wrong in
direction. Operators who read "sub-second" and then watched a single file sit
uncorrected were reading an accurate log against an inaccurate README.

### Changed

- **The README no longer claims a latency it never measured.** The subtitle
  promised "typically <1 s per event", the feature list "sub-second typical
  latency", the comparison table "✓ < 1 s" twice, and the diagram an inotify
  event of "<100 ms". Nothing in the repo measures any of that. What the code
  does is queue a fix and flush it on the *next* event once `NC_BATCH_WINDOW`
  seconds have passed since the last flush; there is no timer, so with no
  further events the queue waits for the `NC_INOTIFY_TIMEOUT` restart or for
  shutdown. The README now describes that mechanism and says outright that no
  figure is published. `docs/ARCHITECTURE.md` said "flushed every
  `NC_BATCH_WINDOW` seconds (or earlier on the next event)", which has the
  dependency backwards, and now matches.

- **A "Known limitations" section stands next to the features.** It names the
  batch-window tail, the root requirement, the Docker-Compose assumption of the
  maintenance script, the single `NEXTCLOUD_DATA_DIR`, and the fact that CI
  lints without running anything, so the platform badges name a target rather
  than a tested matrix.

- **The README carries a CLI Reference quoting `--help` verbatim.** `install.sh`
  and `nextcloud-acl-audit.sh` print their options; both blocks are now the
  actual output, and the two scripts that take no arguments are named as such.

- **"Zero plaintext compose secrets" says what it means.** The wrapper does
  handle plaintext secrets in memory, as `SECURITY.md` states; the claim is
  that the compose file never references them, and the README now claims that
  instead. The systemd hardening bullet lists all seven directives the units
  set rather than three, and the metrics bullet splits the 22 metrics across
  the three components that write them.

- **Typography follows the release-message rules.** 34 em dashes are gone;
  the remaining non-ASCII characters are the box-drawing, arrows and check
  marks of the diagrams and the comparison table.

## [0.1.4] - 2026-08-28: The README matches the code, and GitHub reads the licence

Follow-up to the editorial pass in v0.1.3, which covered the changelog and the
release workflow. The README, the maintenance script header and `LICENSE` were
then read against the code and against the licence metadata GitHub reports;
the corrections are listed below. No runtime
behaviour changes: the daemons, the audit, the maintenance score and every
`NC_*` variable work exactly as in v0.1.3.

### Fixed

- **The README states which ACL entries `mask::---` actually blocks.** It said
  the mask clamps every entry to zero. A POSIX ACL mask caps the named entries
  and `group::`; `user::` and `other::` are outside it, which is why the owner
  of a file keeps full access while `www-data` is refused as a named entry.
  `getfacl` marks the difference itself, printing `#effective:---` only on the
  capped entries. That asymmetry is the reason the problem presents as a
  Nextcloud fault rather than a permission one, so the README now says it.

- **The health score is described as 13 checks of which eight carry points.**
  The feature list claimed 13 categories and then named the eight scoring
  buckets, which read as a miscount in either direction. Sections 2 to 14 of
  `maintenance/nextcloud-maintenance.sh` are the checks, section 1 is the
  Docker precondition that exits before scoring and section 15 is the summary;
  the eight scoring buckets and their weights are now listed with their points.
  The script header carries the same wording. `docs/ARCHITECTURE.md` already
  described the eight and is unchanged.

- **The comparison claim names the set it was checked against.** "The only OSS
  tool that fixes `mask::---`" now reads "the only tool in the comparison
  below", which is the five projects in that table and a claim a reader can
  verify.

### Changed

- **GitHub identifies the project as MIT-licensed.** `LICENSE` carried the
  repository URL on its own line under the copyright notice. GitHub's licence
  detection reads that as a modified text and reports `NOASSERTION`, which
  leaves the licence field on the repository page empty and drops the project
  out of licence-filtered search. The line is gone; the MIT text and the
  copyright notice are byte-for-byte unchanged, and the URL remains in
  `README.md` and in the SPDX header of every script.

## [0.1.3] - 2026-08-28: Release pages name what a version changes

Editorial release. No runtime behaviour changes: the daemons, the audit, the
maintenance score and every `NC_*` variable work exactly as in v0.1.2. What
changed is how this project describes itself. Each release so far was titled
with its own version number, which the release list already shows next to it,
and the v0.1.0 page carried no notes at all. The older sections were also read
against the tags they describe and corrected where the code contradicted them;
the corrections are listed below.

### Changed

- **Release titles name what the version changes, and the release body is the
  changelog section it belongs to.** The headline now lives in the section
  heading (`## [X.Y.Z] - YYYY-MM-DD: headline`), and the `Extract changelog
  section` step in `.github/workflows/release.yml` reads it into the `name:` of
  the `softprops/action-gh-release` step. Title and body therefore come from one
  source and cannot drift apart. If a heading carries no headline the workflow
  logs a warning and falls back to the tag name. The same step now strips
  leading blank lines from the extracted notes, so a published body matches its
  section byte for byte.

- **The health score covers thirteen categories, and all thirteen are named.**
  The `[0.1.0]` entry listed twelve of them; `trashbin and versions` was
  missing. The count is unchanged and was recounted against the tag: sections 2
  to 14 of `maintenance/nextcloud-maintenance.sh` are the checks, section 1 is
  the Docker precondition that exits before scoring, section 15 is the summary.

- **The shared library entry names the scripts that use it.** `[0.1.0]` said the
  six functions were "used by every service". `services/nextcloud-compose-wrapper.sh`
  does not source `lib/nextcloud-permissions.sh`; the two correctors, the audit
  and `maintenance/nextcloud-maintenance.sh` do.

- **The lint job is named with the branch it guards.** `[0.1.0]` said CI ran "on
  every push and pull request". `.github/workflows/lint.yml` triggers on pushes
  to `main` and on pull requests against `main`; a push to any other branch runs
  nothing.

- **The upstream ACL issue is described instead of quoted.** `[0.1.0]` put a
  phrase in quotation marks next to `nextcloud/server#32934` that does not
  appear in that issue.

- **The v0.1.0 release page carries its changelog section.** The `[0.1.1]` entry
  closed with the sentence that v0.1.0 would be left as it was; that sentence is
  withdrawn. It conflated two things: the changelog text, which is only rewritten
  in a deliberate editorial pass such as this one, and a release body that was
  never written at all. No tag was moved.

- **Entries lead with what changes for an operator; the file, function or
  variable follows in the paragraph below.** Punctuation is plain ASCII
  throughout: ranges and value changes are written out (`600 to 664`) instead of
  using arrows, and em dashes were replaced by the punctuation mark or the word
  they stood for.

Unchanged in the older sections: every measured value, every path, every
function name, every metric name and every version heading date.

## [0.1.2] - 2026-08-12: Both correctors start from a checkout

### Fixed

- **The two corrector scripts could not be started from a checkout.**
  `services/nextcloud-acl-corrector.sh` and
  `services/nextcloud-permission-corrector.sh` were committed with mode `644`,
  so a direct call (`./services/nextcloud-acl-corrector.sh`) ended in
  `Permission denied`. Deployed installations were never affected:
  `install.sh` installs both with `install -m 0755`. Both now ship as `755`,
  matching the other three scripts in `services/` and `maintenance/`.

## [0.1.1] - 2026-08-09: Two CI checks that reported success without checking

Maintenance release. No runtime behaviour changes: the daemons, the audit, the
maintenance score and every `NC_*` variable work exactly as in v0.1.0. What
changed is the machinery around them, namely two checks that looked green
without checking anything.

### Fixed

- **The `systemd-validate` CI job reported success for every unit, whatever it
  contained.** It ran `systemd-analyze verify --no-pager "$unit" || true`. That
  `|| true` was not gratuitous: `verify` always exits non-zero when the binaries
  named in `ExecStart=` are absent, and on a runner they always are, so all
  three `.service` files exit 1 for that reason alone. But swallowing the exit
  code swallowed every *other* finding with it. Verified by injecting a typo:
  `NoNewPrivilegess=` produces `Unknown key name` and exit 1, and the old job
  reported success anyway. The job now stubs each `Exec*` path with an empty
  executable before verifying, so the check is sharp for unknown directives,
  unknown sections and malformed units. It also runs from inside `systemd/` so
  that `nextcloud-acl-audit.timer` resolves its
  `Requires=nextcloud-acl-audit.service` against the repository.

  Known limit, documented in the job itself: `verify` checks grammar, not
  semantics. A bad *value* on a valid key (`Restart=alwaysss`) still passes with
  exit 0 and no output. Changing a directive's value is not covered by CI and
  has to be read against `man systemd.service` and `man systemd.timer`.

- **The v0.1.0 release page showed a link to the commit list instead of release
  notes.** `release.yml` used `generate_release_notes: true`, and this
  repository's history consists of bare `vX.Y.Z` commit subjects. The result was
  a body of 88 characters standing in for a 60-line changelog section. The
  workflow now cuts the matching `CHANGELOG.md` section with `sed` and passes it
  as `body_path`; a tag with no changelog section fails the workflow instead of
  publishing an empty release.

### Changed

- **Local tooling notes stay out of the published tree.** `.gitignore` covers
  the AI-assistant workspace (`.claude/`, `CLAUDE.md`) and the
  `release-notes.md` scratch file the release workflow writes. Without the first
  entry, those notes would have been published with the next release.

## [0.1.0] - 2026-05-14: Nextcloud ownership and ACL masks repaired as files arrive

Initial public preview release. The API and configuration surface are
still subject to change before v1.0.0; expect refinements based on early
user feedback. Production-tested in a private deployment since October
2025.

### Added

- **Files written by external tools stay reachable in Nextcloud.**
  `services/nextcloud-acl-corrector.sh` is an inotify daemon that restores the
  POSIX ACL mask (`NC_TARGET_ACL_MASK`, default `rwx`) on newly created files.
  Samba and comparable tools leave `mask::---` behind, which blocks access even
  when the ACL entries themselves are correct; the case is described in
  `nextcloud/server#32934`. No manual intervention.

- **Files arriving over Samba, rsync or NFS no longer need a manual `chown`.**
  `services/nextcloud-permission-corrector.sh` is an inotify daemon that
  corrects ownership (`<user>:<user>` to `<user>:www-data`) and POSIX bits
  (`600` to `664`, `700` to `775`). All four targets are configurable through
  `NC_TARGET_OWNER`, `NC_TARGET_GROUP`, `NC_TARGET_PERM_FILE` and
  `NC_TARGET_PERM_DIR`.

- **What the event-driven daemons miss is caught within a day.**
  `services/nextcloud-acl-audit.sh` is a full-directory audit scheduled by a
  systemd timer (default: daily 03:00). It covers the cases inotify cannot:
  downtime, bulk imports, and queue overflows older than the rescan window,
  which is `NC_BATCH_WINDOW` seconds wide.

- **Compose files no longer have to carry credentials.**
  `services/nextcloud-compose-wrapper.sh` wraps `docker compose` and injects
  secrets into the environment before the call. Two backends, selected through
  `NC_SECRETS_BACKEND`: `env` sources a file that has to be mode `600` or `400`
  and refuses to run otherwise, `vaultwarden` looks the values up through the
  Bitwarden-compatible `bw` CLI.

- **One command answers whether the installation is healthy.**
  `maintenance/nextcloud-maintenance.sh` runs a 100-point health assessment
  across 13 categories (container health, database connection, Redis cache,
  permission and ACL health, auto-fixer services, database optimisation,
  storage, cache and thumbnails, trashbin and versions, security and
  compliance, cron, network, metrics health). The exit code reflects HEALTHY
  (0), DEGRADED (1), CRITICAL (2), which makes it usable as a periodic probe.
  Database credentials are resolved from Nextcloud's own
  `occ config:system:get` (works across official, linuxserver.io, and custom
  images) with `NC_DB_USER`, `NC_DB_PASSWORD` and `NC_DB_NAME` overrides.
  MariaDB, MySQL and PostgreSQL container images are supported; `MYSQL_PWD` and
  `PGPASSWORD` pass the credentials.

- **The permission and ACL logic exists once, not once per daemon.**
  `lib/nextcloud-permissions.sh` holds six check and fix functions, sourced by
  both correctors, the audit and `maintenance/nextcloud-maintenance.sh`. It
  resolves the target ownership from the `NC_TARGET_OWNER` and
  `NC_TARGET_GROUP` variables and falls back to the UID 1000 user. Any UID
  combined with the target group counts as correct ownership, so multi-user
  setups are left alone.

- **The daemons run confined and survive a reboot.** `systemd/` ships service
  files for both inotify daemons plus a `service` and `timer` pair for the
  audit. All units read
  `EnvironmentFile=/etc/nextcloud-automation-toolkit/.env`, declare a
  `StateDirectory=`, and carry the hardening triplet `NoNewPrivileges`,
  `ProtectSystem=strict` and `PrivateTmp`.

- **Every configuration variable is documented where it is set.**
  `.env.example` lists them all with inline comments, grouped by component.

- **A single command installs the toolkit system-wide.** `install.sh` places
  the scripts, library, units and config under `/usr/local/bin`,
  `/usr/local/lib`, `/etc/systemd/system` and
  `/etc/nextcloud-automation-toolkit`, checks its prerequisites first, and is
  idempotent. `--prefix` moves the first two.

- **Setup, architecture, metrics and failure modes are written down.**
  `docs/SETUP.md`, `docs/ARCHITECTURE.md`, `docs/PROMETHEUS_METRICS.md` and
  `docs/TROUBLESHOOTING.md`.

- **The daemons can be alerted on, not just watched.** 22 Prometheus
  textfile-collector metrics are written to three `.prom` files;
  `docs/PROMETHEUS_METRICS.md` suggests alert rules for them.

- **Nothing reaches `main` unlinted.** GitHub Actions runs ShellCheck and Bash
  syntax validation on pushes to `main` and on pull requests against it
  (`.github/workflows/lint.yml`).

- **The repository states how to contribute and how to report a problem.**
  `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, `SECURITY.md` and `LICENSE` (MIT).

[Unreleased]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.5...HEAD
[0.1.5]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.4...v0.1.5
[0.1.4]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.3...v0.1.4
[0.1.3]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.2...v0.1.3
[0.1.2]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/fidpa/nextcloud-automation-toolkit/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/fidpa/nextcloud-automation-toolkit/releases/tag/v0.1.0
