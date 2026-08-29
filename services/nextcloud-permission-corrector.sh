#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud Permission Corrector - Event-driven Ownership + POSIX Permission Fix
#
# Monitors NEXTCLOUD_DATA_DIR via inotify and corrects:
#   - Ownership: <user>:<user> → <user>:www-data
#   - POSIX permissions: 600 → 664 (files) / 700 → 775 (dirs)
#
# Triggered by external tools (Samba, rsync) that store files with
# user-only ownership, blocking Nextcloud container access.
#
# Complementary to nextcloud-acl-corrector.sh (which handles ACL masks).
#
# Configuration via environment variables (see .env.example):
#   NEXTCLOUD_DATA_DIR        - Directory to watch (required)
#   NC_TARGET_OWNER           - Target owner (default: UID 1000 user)
#   NC_TARGET_GROUP           - Target group (default: www-data)
#   NC_TARGET_PERM_FILE       - Octal file perms (default: 664)
#   NC_TARGET_PERM_DIR        - Octal dir perms (default: 775)
#   NC_METRICS_DIR            - Prometheus textfile dir
#   NC_INOTIFY_TIMEOUT        - inotifywait timeout (default: 3600)
#   NC_BATCH_WINDOW           - Batch window seconds (default: 3)
#   NC_LIB_DIR                - Library directory (auto-detected)
#
# Runs as systemd service. Manual: sudo ./services/nextcloud-permission-corrector.sh

set -u
set -o posix

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
readonly SCRIPT_DIR
readonly SCRIPT_VERSION="0.1.5"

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

set +e
set -u
set -o pipefail
shopt -s lastpipe

# ============================================================================
# Configuration
# ============================================================================

readonly WATCHED_DIR="${NEXTCLOUD_DATA_DIR:?NEXTCLOUD_DATA_DIR must be set}"
readonly METRICS_DIR="${NC_METRICS_DIR:-/var/lib/node_exporter/textfile_collector}"
readonly METRICS_FILE="${METRICS_DIR}/nextcloud_permission_corrector.prom"
readonly INOTIFY_TIMEOUT="${NC_INOTIFY_TIMEOUT:-3600}"
readonly BATCH_WINDOW="${NC_BATCH_WINDOW:-3}"
readonly INITIAL_SCAN_BATCH_SIZE="${NC_INITIAL_SCAN_BATCH:-100}"
readonly INITIAL_SCAN_DELAY_MS="${NC_INITIAL_SCAN_DELAY_MS:-100}"

OWNERSHIP_FIXES=0
PERMISSION_FIXES=0
ERRORS=0
SKIPPED=0
QUEUE_OVERFLOWS=0
EVENTS_PROCESSED=0
SERVICE_START_TIMESTAMP=$(date +%s)
LAST_FIX_TIMESTAMP=0

declare -A PENDING_FIXES=()
LAST_BATCH_TIME=0

# ============================================================================
# Logging
# ============================================================================

log() {
    local level="$1"
    shift
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" >&2
}

log_info()  { log "INFO" "$@"; }
log_warn()  { log "WARN" "$@"; }
log_error() { log "ERROR" "$@"; }
log_debug() { [[ "${NC_LOG_DEBUG:-false}" == "true" ]] && log "DEBUG" "$@"; }

# ============================================================================
# Dependency check
# ============================================================================

check_dependencies() {
    local missing=()
    command -v inotifywait &>/dev/null || missing+=("inotify-tools")
    command -v chown &>/dev/null || missing+=("coreutils")
    command -v chmod &>/dev/null || missing+=("coreutils")

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing dependencies: ${missing[*]}"
        log_error "Install: sudo apt-get install ${missing[*]}"
        return 1
    fi
    return 0
}

# ============================================================================
# Event handling
# ============================================================================

process_event() {
    local event_dir="$1" event_type="$2" event_file="$3"
    local full_path="${event_dir}${event_file}"

    ((EVENTS_PROCESSED++)) || true
    log_debug "Event: $event_type on $full_path"

    [[ ! -e "$full_path" ]] && return 0

    local needs_fix=false
    check_ownership "$full_path" && needs_fix=true
    check_permissions "$full_path" && needs_fix=true

    if [[ "$needs_fix" == true ]]; then
        PENDING_FIXES["$full_path"]=1
        local current_time
        current_time=$(date +%s)
        if (( current_time - LAST_BATCH_TIME >= BATCH_WINDOW )); then
            process_batch_fixes
        fi
    else
        ((SKIPPED++)) || true
    fi
    return 0
}

process_batch_fixes() {
    [[ ${#PENDING_FIXES[@]} -eq 0 ]] && return 0

    log_info "Processing ${#PENDING_FIXES[@]} pending fixes..."
    local batch_count=0

    for path in "${!PENDING_FIXES[@]}"; do
        if [[ ! -e "$path" ]]; then
            unset 'PENDING_FIXES[$path]'
            continue
        fi

        if check_ownership "$path"; then
            if fix_ownership "$path"; then
                ((OWNERSHIP_FIXES++)) || true
                ((batch_count++)) || true
                LAST_FIX_TIMESTAMP=$(date +%s)
                log_info "Fixed ownership: $path → ${NC_TARGET_OWNER}:${NC_TARGET_GROUP}"
            else
                ((ERRORS++)) || true
                log_error "Failed to fix ownership: $path"
            fi
        fi

        if check_permissions "$path"; then
            if fix_permissions "$path"; then
                ((PERMISSION_FIXES++)) || true
                ((batch_count++)) || true
                LAST_FIX_TIMESTAMP=$(date +%s)
                local target_perm="$NC_TARGET_PERM_FILE"
                [[ -d "$path" ]] && target_perm="$NC_TARGET_PERM_DIR"
                log_info "Fixed permissions: $path → $target_perm"
            else
                ((ERRORS++)) || true
                log_error "Failed to fix permissions: $path"
            fi
        fi

        unset 'PENDING_FIXES[$path]'
    done

    log_info "Batch complete: $batch_count fixes applied"
    LAST_BATCH_TIME=$(date +%s)
    update_metrics
    return 0
}

# ============================================================================
# Prometheus metrics
# ============================================================================

update_metrics() {
    [[ -d "$METRICS_DIR" ]] || mkdir -p "$METRICS_DIR" 2>/dev/null || return 1

    local temp_file
    temp_file=$(mktemp -p /tmp) || return 1

    local uptime=$(( $(date +%s) - SERVICE_START_TIMESTAMP ))
    local total_fixes=$((OWNERSHIP_FIXES + PERMISSION_FIXES))

    {
        echo "# HELP nextcloud_permission_fixes_total Ownership + POSIX permission fixes"
        echo "# TYPE nextcloud_permission_fixes_total counter"
        echo "nextcloud_permission_fixes_total $total_fixes"
        echo ""
        echo "# HELP nextcloud_permission_fixer_uptime_seconds Service uptime"
        echo "# TYPE nextcloud_permission_fixer_uptime_seconds gauge"
        echo "nextcloud_permission_fixer_uptime_seconds $uptime"
        echo ""
        echo "# HELP nextcloud_permission_fixer_events_processed_total inotify events processed"
        echo "# TYPE nextcloud_permission_fixer_events_processed_total counter"
        echo "nextcloud_permission_fixer_events_processed_total $EVENTS_PROCESSED"
        echo ""
        echo "# HELP nextcloud_permission_fixer_errors_total Total fix errors"
        echo "# TYPE nextcloud_permission_fixer_errors_total counter"
        echo "nextcloud_permission_fixer_errors_total $ERRORS"
        echo ""
        echo "# HELP nextcloud_permission_fixer_last_fix_timestamp Last fix Unix timestamp"
        echo "# TYPE nextcloud_permission_fixer_last_fix_timestamp gauge"
        echo "nextcloud_permission_fixer_last_fix_timestamp $LAST_FIX_TIMESTAMP"
        echo ""
        echo "# HELP nextcloud_permission_fixer_running Service running (1=running, 0=stopped)"
        echo "# TYPE nextcloud_permission_fixer_running gauge"
        echo "nextcloud_permission_fixer_running 1"
        echo ""
        echo "# HELP nextcloud_permission_fixer_skipped_total Paths already correct"
        echo "# TYPE nextcloud_permission_fixer_skipped_total counter"
        echo "nextcloud_permission_fixer_skipped_total $SKIPPED"
        echo ""
        echo "# HELP nextcloud_permission_fixer_queue_overflows_total inotify queue overflows"
        echo "# TYPE nextcloud_permission_fixer_queue_overflows_total counter"
        echo "nextcloud_permission_fixer_queue_overflows_total $QUEUE_OVERFLOWS"
    } > "$temp_file"

    if mv "$temp_file" "$METRICS_FILE" 2>/dev/null; then
        chmod 644 "$METRICS_FILE" 2>/dev/null
    else
        log_warn "Failed to update metrics"
        rm -f "$temp_file" 2>/dev/null
        return 1
    fi
}

handle_queue_overflow() {
    ((QUEUE_OVERFLOWS++)) || true
    log_warn "inotify queue overflow! Rescanning recent files..."

    local rescan_count=0
    while IFS= read -r -d '' file; do
        if check_ownership "$file" || check_permissions "$file"; then
            PENDING_FIXES["$file"]=1
            ((rescan_count++)) || true
        fi
    done < <(find -L "${WATCHED_DIR}/" -type f -newermt "-${BATCH_WINDOW} seconds" -print0 2>/dev/null)

    log_info "Overflow rescan: $rescan_count files queued"
    process_batch_fixes
    update_metrics
}

initial_scan() {
    log_info "Startup scan of: $WATCHED_DIR"
    local scan_count=0
    local start_time
    start_time=$(date +%s)

    local total_files
    total_files=$(find -L "${WATCHED_DIR}/" -type f 2>/dev/null | wc -l)
    total_files=${total_files:-0}
    log_info "Found $total_files files to scan"

    local -a batch=()
    local batch_num=1

    while IFS= read -r -d '' file; do
        ((scan_count++)) || true
        batch+=("$file")

        if [[ ${#batch[@]} -ge $INITIAL_SCAN_BATCH_SIZE ]]; then
            log_debug "Processing batch $batch_num ($scan_count/$total_files)"
            for f in "${batch[@]}"; do
                local needs_fix=false
                check_ownership "$f" && needs_fix=true
                check_permissions "$f" && needs_fix=true
                [[ "$needs_fix" == true ]] && PENDING_FIXES["$f"]=1
            done

            [[ ${#PENDING_FIXES[@]} -gt 0 ]] && process_batch_fixes

            batch=()
            ((batch_num++)) || true

            if command -v usleep &>/dev/null; then
                usleep $((INITIAL_SCAN_DELAY_MS * 1000))
            else
                sleep "0.$(printf '%03d' "$INITIAL_SCAN_DELAY_MS")"
            fi
        fi
    done < <(find -L "${WATCHED_DIR}/" -type f -print0 2>/dev/null)

    if [[ ${#batch[@]} -gt 0 ]]; then
        for f in "${batch[@]}"; do
            local needs_fix=false
            check_ownership "$f" && needs_fix=true
            check_permissions "$f" && needs_fix=true
            [[ "$needs_fix" == true ]] && PENDING_FIXES["$f"]=1
        done
        [[ ${#PENDING_FIXES[@]} -gt 0 ]] && process_batch_fixes
    fi

    local duration=$(( $(date +%s) - start_time ))
    log_info "Startup scan complete: $scan_count files in ${duration}s"
}

cleanup() {
    local exit_code="${1:-0}"
    log_info "Shutting down..."

    if [[ ${#PENDING_FIXES[@]} -gt 0 ]]; then
        LAST_BATCH_TIME=0
        process_batch_fixes
    fi

    if [[ -f "$METRICS_FILE" ]]; then
        sed -i 's/nextcloud_permission_fixer_running 1/nextcloud_permission_fixer_running 0/' "$METRICS_FILE" 2>/dev/null
    fi

    log_info "Stopped (ownership: $OWNERSHIP_FIXES, perms: $PERMISSION_FIXES, errors: $ERRORS, skipped: $SKIPPED)"
    exit "$exit_code"
}

# ============================================================================
# Main
# ============================================================================

main() {
    log_info "Nextcloud Permission Corrector v${SCRIPT_VERSION} starting..."
    log_info "Target ownership: ${NC_TARGET_OWNER}:${NC_TARGET_GROUP}"

    if ! check_dependencies; then
        exit 1
    fi

    if [[ ! -d "$WATCHED_DIR" ]]; then
        log_error "Watched directory does not exist: $WATCHED_DIR"
        exit 1
    fi

    trap 'cleanup 0' SIGTERM SIGINT
    update_metrics
    initial_scan

    log_info "Monitoring $WATCHED_DIR (events: create,moved_to; timeout: ${INOTIFY_TIMEOUT}s)"

    while true; do
        inotifywait -m -r -t "$INOTIFY_TIMEOUT" -e create,moved_to --format '%w|%e|%f' "$WATCHED_DIR" 2>&1 | \
        while IFS='|' read -r event_dir event_type event_file; do
            if [[ "$event_dir" =~ "Event queue overflow" ]] || [[ "$event_type" =~ "overflow" ]]; then
                handle_queue_overflow
                continue
            fi
            if [[ "$event_dir" == "Watches established." ]] || [[ "$event_dir" =~ ^Setting ]]; then
                continue
            fi
            if [[ "$event_dir" =~ "Timed out" ]] || [[ -z "$event_dir" ]]; then
                log_info "inotifywait timeout — graceful restart"
                break
            fi
            process_event "$event_dir" "$event_type" "$event_file"
            :
        done

        local inotify_exit=${PIPESTATUS[0]}
        if [[ $inotify_exit -eq 0 ]] || [[ $inotify_exit -eq 2 ]]; then
            log_info "inotifywait exited normally (code: $inotify_exit), restarting..."
        else
            log_warn "inotifywait exited with code $inotify_exit, restarting in 5s..."
            sleep 5
        fi

        if [[ ${#PENDING_FIXES[@]} -gt 0 ]]; then
            process_batch_fixes
        fi
        sleep 1
        :
    done

    log_error "Main loop exited unexpectedly"
    cleanup 1
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi
