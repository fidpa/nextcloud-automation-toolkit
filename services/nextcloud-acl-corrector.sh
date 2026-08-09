#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud ACL Corrector - Event-driven ACL Mask Auto-fix Daemon
#
# Monitors NEXTCLOUD_DATA_DIR via inotify and automatically restores the
# POSIX ACL mask on newly created files when external tools (e.g. Samba)
# leave it at mask::--- — which silently blocks Nextcloud access despite
# correct ACL entries (see github.com/nextcloud/server/issues/32934).
#
# Configuration via environment variables (see .env.example):
#   NEXTCLOUD_DATA_DIR        - Directory to watch (required)
#   NC_METRICS_DIR            - Prometheus textfile collector directory
#   NC_INOTIFY_TIMEOUT        - inotifywait timeout in seconds (default: 3600)
#   NC_BATCH_WINDOW           - Batch window in seconds (default: 3)
#   NC_INITIAL_SCAN_BATCH     - Files per batch on startup (default: 100)
#   NC_INITIAL_SCAN_DELAY_MS  - Delay between batches (default: 100)
#   NC_LIB_DIR                - Library directory (auto-detected)
#
# Runs as systemd service. Manual run: sudo ./services/nextcloud-acl-corrector.sh
#
# Note: errexit/pipefail disabled — long-running daemon with inotifywait pipe.

set -u
set -o posix

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
readonly SCRIPT_DIR
readonly SCRIPT_VERSION="0.1.1"

# Library directory: env override > sibling lib/ > parent lib/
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
readonly METRICS_FILE="${METRICS_DIR}/nextcloud_acl_corrector.prom"
readonly INOTIFY_TIMEOUT="${NC_INOTIFY_TIMEOUT:-3600}"
readonly BATCH_WINDOW="${NC_BATCH_WINDOW:-3}"
readonly INITIAL_SCAN_BATCH_SIZE="${NC_INITIAL_SCAN_BATCH:-100}"
readonly INITIAL_SCAN_DELAY_MS="${NC_INITIAL_SCAN_DELAY_MS:-100}"

# Metrics counters
FIXES_TOTAL=0
ERRORS_TOTAL=0
SKIPPED_TOTAL=0
QUEUE_OVERFLOWS=0
EVENTS_PROCESSED=0
STARTUP_SCAN_FILES=0
SERVICE_START_TIMESTAMP=$(date +%s)
LAST_FIX_TIMESTAMP=0

declare -A PENDING_FIXES
LAST_BATCH_TIME=0

# ============================================================================
# Logging
# ============================================================================

log() {
    local level="$1"
    shift
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" >&2
}

log_info()    { log "INFO" "$@"; }
log_warn()    { log "WARN" "$@"; }
log_error()   { log "ERROR" "$@"; }
log_debug()   { [[ "${NC_LOG_DEBUG:-false}" == "true" ]] && log "DEBUG" "$@"; }

# ============================================================================
# Dependency Check
# ============================================================================

check_dependencies() {
    local missing=()
    command -v inotifywait &>/dev/null || missing+=("inotify-tools")
    command -v setfacl &>/dev/null || missing+=("acl")
    command -v getfacl &>/dev/null || missing+=("acl")

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing dependencies: ${missing[*]}"
        log_error "Install: sudo apt-get install ${missing[*]}"
        return 1
    fi
    return 0
}

# ============================================================================
# Fix wrappers with metrics tracking
# ============================================================================

fix_with_metrics() {
    local path="$1"
    log_debug "ACL fix attempt: $path"

    if fix_acl_mask "$path"; then
        ((FIXES_TOTAL++)) || true
        LAST_FIX_TIMESTAMP=$(date +%s)
        log_info "Fixed ACL mask: $path (total: $FIXES_TOTAL)"
        update_metrics
        return 0
    else
        ((ERRORS_TOTAL++)) || true
        log_error "Failed to fix ACL mask: $path"
        update_metrics
        return 1
    fi
}

# ============================================================================
# Batch processing
# ============================================================================

process_batch_fixes() {
    if [[ ${#PENDING_FIXES[@]:-0} -eq 0 ]]; then
        return 0
    fi

    log_info "Processing ${#PENDING_FIXES[@]:-0} pending ACL fixes..."
    local batch_count=0

    for path in "${!PENDING_FIXES[@]}"; do
        if [[ ! -e "$path" ]]; then
            unset 'PENDING_FIXES[$path]'
            continue
        fi

        if check_acl_mask "$path"; then
            fix_with_metrics "$path"
            ((batch_count++)) || true
        else
            ((SKIPPED_TOTAL++)) || true
        fi
        unset 'PENDING_FIXES[$path]'
    done

    log_info "Batch complete: $batch_count fixes applied"
    LAST_BATCH_TIME=$(date +%s)
    return 0
}

# ============================================================================
# Prometheus Metrics (atomic write)
# ============================================================================

update_metrics() {
    [[ -d "$METRICS_DIR" ]] || mkdir -p "$METRICS_DIR" 2>/dev/null || return 1

    local temp_file
    temp_file=$(mktemp -p /tmp) || return 1

    local uptime=$(( $(date +%s) - SERVICE_START_TIMESTAMP ))

    {
        echo "# HELP nextcloud_acl_fixes_total Total number of ACL mask fixes applied"
        echo "# TYPE nextcloud_acl_fixes_total counter"
        echo "nextcloud_acl_fixes_total $FIXES_TOTAL"
        echo ""
        echo "# HELP nextcloud_acl_fixer_errors_total Total number of ACL fix errors"
        echo "# TYPE nextcloud_acl_fixer_errors_total counter"
        echo "nextcloud_acl_fixer_errors_total $ERRORS_TOTAL"
        echo ""
        echo "# HELP nextcloud_acl_fixer_skipped_total Files skipped (already correct mask)"
        echo "# TYPE nextcloud_acl_fixer_skipped_total counter"
        echo "nextcloud_acl_fixer_skipped_total $SKIPPED_TOTAL"
        echo ""
        echo "# HELP nextcloud_acl_fixer_events_processed_total inotify events processed"
        echo "# TYPE nextcloud_acl_fixer_events_processed_total counter"
        echo "nextcloud_acl_fixer_events_processed_total $EVENTS_PROCESSED"
        echo ""
        echo "# HELP nextcloud_acl_fixer_queue_overflows_total inotify queue overflows"
        echo "# TYPE nextcloud_acl_fixer_queue_overflows_total counter"
        echo "nextcloud_acl_fixer_queue_overflows_total $QUEUE_OVERFLOWS"
        echo ""
        echo "# HELP nextcloud_acl_fixer_running Service running status (1=running, 0=stopped)"
        echo "# TYPE nextcloud_acl_fixer_running gauge"
        echo "nextcloud_acl_fixer_running 1"
        echo ""
        echo "# HELP nextcloud_acl_fixer_uptime_seconds Service uptime in seconds"
        echo "# TYPE nextcloud_acl_fixer_uptime_seconds gauge"
        echo "nextcloud_acl_fixer_uptime_seconds $uptime"
        echo ""
        echo "# HELP nextcloud_acl_fixer_last_fix_timestamp Last fix Unix timestamp"
        echo "# TYPE nextcloud_acl_fixer_last_fix_timestamp gauge"
        echo "nextcloud_acl_fixer_last_fix_timestamp $LAST_FIX_TIMESTAMP"
        echo ""
        echo "# HELP nextcloud_acl_fixer_startup_scan_files_total Files scanned at startup"
        echo "# TYPE nextcloud_acl_fixer_startup_scan_files_total gauge"
        echo "nextcloud_acl_fixer_startup_scan_files_total $STARTUP_SCAN_FILES"
    } > "$temp_file"

    if mv "$temp_file" "$METRICS_FILE" 2>/dev/null; then
        chmod 644 "$METRICS_FILE" 2>/dev/null
    else
        log_warn "Failed to update metrics file"
        rm -f "$temp_file" 2>/dev/null
        return 1
    fi
}

# ============================================================================
# Queue overflow recovery
# ============================================================================

handle_queue_overflow() {
    ((QUEUE_OVERFLOWS++)) || true
    log_warn "inotify queue overflow! Rescanning recent files..."

    local rescan_count=0
    while IFS= read -r -d '' file; do
        if check_acl_mask "$file"; then
            PENDING_FIXES["$file"]=1
            ((rescan_count++)) || true
        fi
    done < <(find -L "${WATCHED_DIR}/" -type f -newermt "-${BATCH_WINDOW} seconds" -print0 2>/dev/null)

    log_info "Overflow rescan: $rescan_count files queued"
    process_batch_fixes
    update_metrics
}

# ============================================================================
# Startup scan (100% coverage for existing files)
# ============================================================================

initial_scan() {
    log_info "Startup scan of: $WATCHED_DIR"
    local scan_count=0 fixed_count=0 error_count=0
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
                if check_acl_mask "$f"; then
                    if fix_with_metrics "$f"; then
                        ((fixed_count++)) || true
                    else
                        ((error_count++)) || true
                    fi
                fi
            done

            batch=()
            ((batch_num++)) || true

            if command -v usleep &>/dev/null; then
                usleep $((INITIAL_SCAN_DELAY_MS * 1000))
            else
                sleep "0.$(printf '%03d' "$INITIAL_SCAN_DELAY_MS")"
            fi
            update_metrics
        fi
    done < <(find -L "${WATCHED_DIR}/" -type f -print0 2>/dev/null)

    # Final batch
    if [[ ${#batch[@]} -gt 0 ]]; then
        for f in "${batch[@]}"; do
            if check_acl_mask "$f"; then
                if fix_with_metrics "$f"; then
                    ((fixed_count++)) || true
                else
                    ((error_count++)) || true
                fi
            fi
        done
    fi
    true

    STARTUP_SCAN_FILES=$scan_count
    local duration=$(( $(date +%s) - start_time ))
    log_info "Startup scan complete: $scan_count files in ${duration}s (fixed: $fixed_count, errors: $error_count)"
    update_metrics
}

# ============================================================================
# Event processing
# ============================================================================

process_event() {
    local event_dir="$1" event_type="$2" event_file="$3"
    local full_path="${event_dir}${event_file}"

    ((EVENTS_PROCESSED++)) || true
    log_debug "Event: $event_type on $full_path"

    if check_acl_mask "$full_path"; then
        PENDING_FIXES["$full_path"]=1
        local current_time
        current_time=$(date +%s)
        if (( current_time - LAST_BATCH_TIME >= BATCH_WINDOW )); then
            process_batch_fixes
        fi
    else
        ((SKIPPED_TOTAL++)) || true
    fi
    return 0
}

cleanup() {
    local exit_code="${1:-0}"
    log_info "Shutting down..."

    if [[ ${#PENDING_FIXES[@]:-0} -gt 0 ]]; then
        LAST_BATCH_TIME=0
        process_batch_fixes
    fi

    if [[ -f "$METRICS_FILE" ]]; then
        sed -i 's/nextcloud_acl_fixer_running 1/nextcloud_acl_fixer_running 0/' "$METRICS_FILE" 2>/dev/null
    fi

    log_info "Stopped (fixes: $FIXES_TOTAL, errors: $ERRORS_TOTAL, skipped: $SKIPPED_TOTAL, overflows: $QUEUE_OVERFLOWS)"
    exit "$exit_code"
}

# ============================================================================
# Main
# ============================================================================

main() {
    log_info "Nextcloud ACL Corrector v${SCRIPT_VERSION} starting..."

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

        if [[ ${#PENDING_FIXES[@]:-0} -gt 0 ]]; then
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
