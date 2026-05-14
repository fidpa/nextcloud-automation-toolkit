# Security Policy

## Reporting a Vulnerability

If you discover a security vulnerability in Nextcloud Automation Toolkit,
please report it responsibly:

1. **Do NOT** open a public issue.
2. **Use GitHub Security Advisories**: navigate to the
   [Security tab](https://github.com/fidpa/nextcloud-automation-toolkit/security/advisories)
   and click "Report a vulnerability".
3. **Provide details:**
   - Description of the vulnerability
   - Steps to reproduce
   - Potential impact
   - Suggested fix (if available)

## Response Timeline

- **Initial response:** within 72 hours
- **Status update:** within 7 days
- **Fix timeline:** depends on severity (critical issues are prioritised)

## Supported Versions

Only the most recent `0.x` release receives security fixes during the
pre-1.0 phase. Earlier `0.x` releases are not maintained — please
upgrade if you're on an older preview.

| Version | Supported          |
| ------- | ------------------ |
| 0.1.x   | :white_check_mark: |

## Security Considerations

This toolkit runs as `root` (it must `chown` files outside its own UID) and
modifies POSIX permissions and ACL masks. The threat model worth keeping in
mind:

- **The daemons touch every file in `NEXTCLOUD_DATA_DIR`.** Make sure that
  variable points only at directories you actually own.
- **The compose wrapper handles plaintext secrets** in memory between
  fetch and `docker compose` exec. With the `env` backend, the `.env`
  file must be mode 600 (the wrapper refuses to run otherwise).
- **systemd hardening** is applied by default (`ProtectSystem=strict`,
  `PrivateTmp`, `NoNewPrivileges`). Do not remove these without a
  documented reason.
- **No network listeners.** All scripts are filesystem-local; the only
  outbound traffic is the optional `bw` CLI talking to your Vaultwarden
  server.
- **Inputs from inotify** are filenames in your own data directory.
  Filenames containing shell metacharacters are safe because every
  variable is quoted; if you find a path that breaks this, treat it as a
  security bug and report it.

## Best Practices

When deploying in production:

- Keep `NEXTCLOUD_DATA_DIR` on a filesystem you trust (no untrusted
  bind-mounts from VMs you don't control).
- Use `chmod 600` for `/etc/nextcloud-automation-toolkit/.env` and any
  secrets `.env` file the compose wrapper reads.
- Subscribe to the repository's release notifications so you see CVE
  advisories.
- Keep `node_exporter`'s textfile collector directory readable by
  `node_exporter` only — metrics names are not sensitive but the count
  of fixes per day can leak Nextcloud activity patterns.

## Disclosure Policy

We follow responsible disclosure:

- Security issues are fixed before public disclosure.
- Credit is given to reporters (unless they prefer anonymity).
- CVE IDs are assigned for critical vulnerabilities.
