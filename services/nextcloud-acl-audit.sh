#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud ACL Audit - Scheduled Defense-in-Depth Full-Directory Scan
#
# Performs a complete scan of NEXTCLOUD_DATA_DIR to detect and fix any
# ACL mask issues. Runs independently from the event-driven corrector
# as a safety net for cases the daemon missed (daemon restart, races,
# bulk imports during downtime).
#
# Designed for periodic execution via systemd timer (default: daily 03:00).
#
# Configuration via environment variables (see .env.example):
#   NEXTCLOUD_DATA_DIR   - Directory to audit (required)
#   NC_METRICS_DIR       - Prometheus textfile dir
#   NC_LIB_DIR           - Library directory (auto-detected)
#
# Options:
#   --dry-run    Report issues without fixing them
#   --quiet      Suppress info logs, only show warnings/errors

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
readonly SCRIPT_DIR
readonly SCRIPT_VERSION="0.1.2"

NC_LIB_DIR="${NC_LIB_DIR:-}"
if [[ -z "$NC_LIB_DIR" ]]; then
    if [[ -f "${SCRIPT_DIR}/../lib/nextcloud-permissions.sh" ]]; then
        NC_LIB_DIR="${SCRIPT_DIR}/../lib"
    elif [[ -f "/usr/local/lib/nextcloud-automation-toolkit/nextcloud-permissions.sh" ]]; then
        NC_LIB_DIR="/usr/local/lib/nextcloud-automation-toolkit"
    fi
fi

# shellcheck source=../lib/nextcloud-permissions.sh
source "${NC_LIB_DIR}/nextcloud-permissions.sh" || {
    echo "ERROR: Failed to source nextcloud-permissions.sh from ${NC_LIB_DIR}" >&2
    exit 1
}

readonly WATCHED_DIR="${NEXTCLOUD_DATA_DIR:?NEXTCLOUD_DATA_DIR must be set}"
readonly METRICS_DIR="${NC_METRICS_DIR:-/var/lib/node_exporter/textfile_collector}"
readonly METRICS_FILE="${METRICS_DIR}/nextcloud_acl_audit.prom"

DRY_RUN=false
QUIET_MODE=false

FILES_SCANNED=0
ISSUES_FOUND=0
ISSUES_FIXED=0
ERRORS=0
AUDIT_DURATION=0

log() {
    local level="$1"
    shift
    [[ "$QUIET_MODE" == true ]] && [[ "$level" == "INFO" ]] && return 0
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" >&2
}

log_info()  { log "INFO" "$@"; }
log_warn()  { log "WARN" "$@"; }
log_error() { log "ERROR" "$@"; }

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --dry-run) DRY_RUN=true; shift ;;
            --quiet)   QUIET_MODE=true; shift ;;
            --help|-h)
                cat <<EOF
Usage: $0 [--dry-run] [--quiet]

Defense-in-depth ACL audit for Nextcloud data directory.

Options:
  --dry-run    Report issues without fixing them
  --quiet      Suppress info logs (warnings/errors only)
  --help, -h   Show this help

Environment:
  NEXTCLOUD_DATA_DIR  Directory to audit (required)
  NC_METRICS_DIR      Prometheus metrics dir (default: /var/lib/node_exporter/textfile_collector)
EOF
                exit 0
                ;;
            *)
                log_error "Unknown argument: $1"
                exit 1
                ;;
        esac
    done
}

fix_acl_with_dryrun() {
    local path="$1"

    if [[ "$DRY_RUN" == true ]]; then
        log_warn "[DRY-RUN] Would fix ACL mask: $path"
        return 0
    fi

    if fix_acl_mask "$path"; then
        ((ISSUES_FIXED++)) || true
        log_info "Fixed ACL mask: $path"
        return 0
    else
        ((ERRORS++)) || true
        log_error "Failed to fix ACL mask: $path"
        return 1
    fi
}

update_metrics() {
    [[ -d "$METRICS_DIR" ]] || mkdir -p "$METRICS_DIR" 2>/dev/null || return 1

    local temp_file
    temp_file=$(mktemp -p /tmp) || return 1

    {
        echo "# HELP nextcloud_acl_audit_total_files Total files scanned in last audit"
        echo "# TYPE nextcloud_acl_audit_total_files gauge"
        echo "nextcloud_acl_audit_total_files $FILES_SCANNED"
        echo ""
        echo "# HELP nextcloud_acl_audit_fixed_total Total ACL issues fixed in last audit"
        echo "# TYPE nextcloud_acl_audit_fixed_total gauge"
        echo "nextcloud_acl_audit_fixed_total $ISSUES_FIXED"
        echo ""
        echo "# HELP nextcloud_acl_audit_errors_total Errors during last audit"
        echo "# TYPE nextcloud_acl_audit_errors_total gauge"
        echo "nextcloud_acl_audit_errors_total $ERRORS"
        echo ""
        echo "# HELP nextcloud_acl_audit_duration_seconds Audit duration"
        echo "# TYPE nextcloud_acl_audit_duration_seconds gauge"
        echo "nextcloud_acl_audit_duration_seconds $AUDIT_DURATION"
        echo ""
        echo "# HELP nextcloud_acl_audit_last_run_timestamp Last audit Unix timestamp"
        echo "# TYPE nextcloud_acl_audit_last_run_timestamp gauge"
        echo "nextcloud_acl_audit_last_run_timestamp $(date +%s)"
    } > "$temp_file"

    if mv "$temp_file" "$METRICS_FILE" 2>/dev/null; then
        chmod 644 "$METRICS_FILE" 2>/dev/null
    else
        log_warn "Failed to update metrics file"
        rm -f "$temp_file" 2>/dev/null
        return 1
    fi
}

run_audit() {
    local start_time
    start_time=$(date +%s)

    log_info "Nextcloud ACL Audit v${SCRIPT_VERSION} starting (dry-run: $DRY_RUN)"

    if [[ ! -d "$WATCHED_DIR" ]]; then
        log_error "Watched directory does not exist: $WATCHED_DIR"
        exit 1
    fi

    while IFS= read -r -d '' file; do
        ((FILES_SCANNED++)) || true

        if check_acl_mask "$file"; then
            ((ISSUES_FOUND++)) || true
            fix_acl_with_dryrun "$file"
        fi

        if [[ "$QUIET_MODE" == false ]] && (( FILES_SCANNED % 500 == 0 )); then
            log_info "Progress: $FILES_SCANNED files scanned, $ISSUES_FOUND issues..."
        fi
    done < <(find "$WATCHED_DIR" -type f -print0 2>/dev/null)

    AUDIT_DURATION=$(( $(date +%s) - start_time ))
    update_metrics

    local mode_suffix=""
    [[ "$DRY_RUN" == true ]] && mode_suffix=" (DRY-RUN)"

    log_info "Audit complete${mode_suffix}: $FILES_SCANNED files in ${AUDIT_DURATION}s (found: $ISSUES_FOUND, fixed: $ISSUES_FIXED, errors: $ERRORS)"

    if (( ISSUES_FOUND > 0 )) && [[ "$DRY_RUN" == false ]]; then
        log_warn "Unexpected ACL issues detected — event-driven corrector may have missed events."
    fi

    (( ERRORS > 0 )) && return 1
    return 0
}

main() {
    parse_args "$@"
    run_audit
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
