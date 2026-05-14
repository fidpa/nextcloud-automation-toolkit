# Contributing to Nextcloud Automation Toolkit

Thanks for considering a contribution! Bug reports, feature ideas, and
pull requests are all welcome.

## Code of Conduct

This project follows the [Contributor Covenant](CODE_OF_CONDUCT.md). By
participating you agree to abide by it.

## Getting Started

### Development Setup

1. **Fork the repository** on GitHub.
2. **Clone your fork:**
   ```bash
   git clone https://github.com/YOUR_USERNAME/nextcloud-automation-toolkit.git
   cd nextcloud-automation-toolkit
   ```
3. **Install ShellCheck** for linting (same check the CI runs):
   ```bash
   # Ubuntu/Debian
   sudo apt install shellcheck

   # macOS
   brew install shellcheck
   ```

### Project Structure

```
nextcloud-automation-toolkit/
├── services/      # inotify daemons + compose wrapper
├── maintenance/   # health-check script
├── lib/           # shared library
├── systemd/       # unit files
├── docs/          # user documentation
└── .github/       # CI workflows
```

## How to Contribute

### Reporting Bugs

Before opening a bug report, please check existing issues for duplicates.
Useful bug reports include:

- A clear, descriptive title
- Exact steps to reproduce
- Expected vs. actual behaviour
- Environment: OS, Bash version, Nextcloud version, Docker version
- Relevant journal logs (`journalctl -u <service> --since "1 hour ago"`)
- Output of `getfacl` for affected files when reporting ACL issues

### Suggesting Features

Open an issue describing:

- The problem you're trying to solve (not just the solution you want)
- Alternatives you've considered
- Why this would be useful to more than just your setup

### Pull Requests

1. **Create a feature branch** from `main`:
   ```bash
   git checkout -b feature/your-feature-name
   ```

2. **Make your changes** following the coding standards below.

3. **Test locally:**
   ```bash
   shellcheck services/*.sh maintenance/*.sh lib/*.sh install.sh
   find . -name "*.sh" -print0 | xargs -0 -I{} bash -n {}
   ```

4. **Test the affected scripts** against a real (or test) Nextcloud
   install. Permission/ACL fixes are easy to get subtly wrong; a quick
   `getfacl` before/after is worth more than any unit test.

5. **Update documentation** if behaviour, env vars, or metrics change.

6. **Add a `CHANGELOG.md` entry** under `## [Unreleased]`.

7. **Commit** with a clear message describing the change.

8. **Open a Pull Request** linking the issue it resolves, if any.

## Coding Standards

### Bash style

- `#!/usr/bin/env bash` shebang
- 3-line SPDX header on every script (Copyright / License / Project URL)
- `set -uo pipefail` for short-lived scripts. Long-running inotify
  daemons use `set -u` only (errexit + process substitution don't mix
  well with `inotifywait` pipes) — comment the choice if you deviate.
- **Quote variables**: `"$var"` not `$var`.
- **One responsibility per function** — if a function does two things,
  split it.
- **No hardcoded paths** beyond well-known FHS locations
  (`/var/lib/...`, `/etc/...`). Anything site-specific is a config
  variable with a sensible default.
- **English comments and identifiers.**
- **Comments explain *why*, not *what*.** Well-named functions
  document themselves.

Example:

```bash
#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit

set -uo pipefail

my_function() {
    local input="$1"
    if [[ -z "$input" ]]; then
        echo "Error: input required" >&2
        return 1
    fi
    # Why this is a `printf` not `echo`: input may contain backslashes
    printf '%s\n' "Processing: $input"
}
```

### Metrics

If you add or change a Prometheus metric, update
`docs/PROMETHEUS_METRICS.md` in the same PR. Metric names follow the
existing pattern: `nextcloud_<component>_<measurement>_<unit>`.

### systemd units

- Preserve security hardening (`NoNewPrivileges`, `ProtectSystem=strict`,
  `PrivateTmp`). If a new feature needs more privilege, justify it in the
  PR description.
- Add `ReadWritePaths=` for any new directories the script writes to.
- Update `EnvironmentFile=` references if you add new config files.

## Release Process

Maintainer-only. Releases follow semantic versioning:

- **MAJOR** — breaking changes (renamed env vars, removed scripts,
  changed CLI flags)
- **MINOR** — new features (new metric, new env var, new script)
- **PATCH** — bug fixes, doc fixes

## Questions?

Open an issue with the `question` label, or comment on an existing PR.
