#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud Maintenance - 100-Point Health Assessment across 13 Categories
#
# Comprehensive health check for Docker-Compose-based Nextcloud deployments.
# Goes beyond the built-in serverinfo endpoint by checking auto-fixer
# services, ACL/permission health, storage usage, cron lag, and external
# reachability.
#
# Configuration via environment variables (see .env.example):
#   NEXTCLOUD_DATA_DIR        - Nextcloud data directory (required)
#   NC_CONTAINER_APP          - App container name (default: nextcloud)
#   NC_CONTAINER_DB           - DB container name (default: nextcloud-mariadb)
#   NC_CONTAINER_REDIS        - Redis container name (default: nextcloud-redis)
#   NC_CONTAINER_ACL          - ACL corrector container (default: nextcloud-acl-corrector)
#   NC_CONTAINER_PERM         - Permission corrector container (default: nextcloud-permission-corrector)
#   NC_DB_TYPE                - "mysql", "mariadb", or "postgres" (default: mysql)
#   NC_DB_USER                - DB user override (default: occ config:system:get dbuser)
#   NC_DB_PASSWORD            - DB password override (default: occ config:system:get dbpassword)
#   NC_DB_NAME                - DB name override (default: occ config:system:get dbname)
#   NC_LAN_URL                - LAN URL for status check (optional)
#   NC_EXT_URL                - External URL for status check (optional)
#   NC_METRICS_DIR            - Prometheus textfile dir (optional)
#   NC_LIB_DIR                - Library directory (auto-detected)
#
# Output: 13 checks, eight of them scored, 100 points total, plus
#         recommendations.
# Score: >= 90 HEALTHY, 70-89 DEGRADED, < 70 CRITICAL.

set -uo pipefail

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

# ============================================================================
# Configuration
# ============================================================================

readonly DATA_DIR="${NEXTCLOUD_DATA_DIR:?NEXTCLOUD_DATA_DIR must be set}"
readonly CONTAINER_APP="${NC_CONTAINER_APP:-nextcloud}"
readonly CONTAINER_DB="${NC_CONTAINER_DB:-nextcloud-mariadb}"
readonly CONTAINER_REDIS="${NC_CONTAINER_REDIS:-nextcloud-redis}"
readonly CONTAINER_ACL="${NC_CONTAINER_ACL:-nextcloud-acl-corrector}"
readonly CONTAINER_PERM="${NC_CONTAINER_PERM:-nextcloud-permission-corrector}"
readonly DB_TYPE="${NC_DB_TYPE:-mysql}"
readonly LAN_URL="${NC_LAN_URL:-}"
readonly EXT_URL="${NC_EXT_URL:-}"
readonly METRICS_DIR="${NC_METRICS_DIR:-/var/lib/node_exporter/textfile_collector}"

log() {
    local level="$1"
    shift
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" >&2
}

log_info()  { log "INFO" "$@"; }
log_warn()  { log "WARN" "$@"; }
log_error() { log "ERROR" "$@"; }

# ============================================================================
# Section 1: Docker daemon
# ============================================================================

log_info "Starting Nextcloud Maintenance v${SCRIPT_VERSION}"
echo ""
log_info "Checking Docker daemon..."

if ! docker info >/dev/null 2>&1; then
    log_error "Docker daemon not responding"
    log_error "Run: systemctl status docker"
    exit 1
fi
log_info "Docker daemon: OK"
echo ""

# ============================================================================
# Section 2: Container Health (20 points)
# ============================================================================

log_info "Container Health Check..."
echo ""

CONTAINERS=("$CONTAINER_APP" "$CONTAINER_DB" "$CONTAINER_REDIS" "$CONTAINER_ACL" "$CONTAINER_PERM")

declare -i RUNNING=0
declare -i HEALTHY=0
declare -i UNHEALTHY=0
declare -i HEALTH_POINTS=0

for container in "${CONTAINERS[@]}"; do
    STATUS=$(docker inspect --format='{{.State.Status}}' "$container" 2>/dev/null || echo "missing")
    HEALTH=$(docker inspect --format='{{.State.Health.Status}}' "$container" 2>/dev/null || echo "none")

    if [[ "$STATUS" == "running" ]]; then
        RUNNING=$((RUNNING + 1))
        if [[ "$HEALTH" == "healthy" || "$HEALTH" == "none" ]]; then
            HEALTHY=$((HEALTHY + 1))
            log_info "$container: running ($HEALTH)"
        else
            UNHEALTHY=$((UNHEALTHY + 1))
            log_warn "$container: running but $HEALTH"
        fi
    else
        log_error "$container: $STATUS"
    fi
done

echo "   Summary: $RUNNING/${#CONTAINERS[@]} running, $HEALTHY healthy, $UNHEALTHY unhealthy"

if [[ $RUNNING -eq ${#CONTAINERS[@]} && $UNHEALTHY -eq 0 ]]; then
    HEALTH_POINTS=20
    log_info "Score: 20/20 points"
elif [[ $RUNNING -ge 4 && $UNHEALTHY -le 1 ]]; then
    HEALTH_POINTS=12
    log_warn "Score: 12/20 points"
else
    HEALTH_POINTS=0
    log_error "Score: 0/20 points"
fi
echo ""

# ============================================================================
# Section 3: Database Connection (15 points)
# ============================================================================

log_info "Database Connectivity & Status..."
echo ""

DB_POINTS=0

if ! docker inspect "$CONTAINER_APP" >/dev/null 2>&1; then
    log_error "$CONTAINER_APP container not found"
    DB_POINTS=0
elif timeout 10 docker exec "$CONTAINER_APP" php occ status --output=json >/dev/null 2>&1; then
    log_info "Database connection: OK"

    NC_STATUS=$(docker exec "$CONTAINER_APP" php occ status --output=json 2>/dev/null || echo '{}')
    NC_VERSION=$(echo "$NC_STATUS" | jq -r '.versionstring // "unknown"')
    NC_INSTALLED=$(echo "$NC_STATUS" | jq -r '.installed // "false"')
    NC_MAINTENANCE=$(echo "$NC_STATUS" | jq -r '.maintenance // "false"')
    NC_NEEDS_UPGRADE=$(echo "$NC_STATUS" | jq -r '.needsDbUpgrade // "false"')

    echo "   Version: $NC_VERSION"
    echo "   Installed: $NC_INSTALLED"
    echo "   Maintenance Mode: $NC_MAINTENANCE"
    echo "   Needs DB Upgrade: $NC_NEEDS_UPGRADE"

    if [[ "$NC_INSTALLED" == "true" && "$NC_MAINTENANCE" == "false" && "$NC_NEEDS_UPGRADE" == "false" ]]; then
        DB_POINTS=15
        log_info "Score: 15/15 points"
    elif [[ "$NC_INSTALLED" == "true" && "$NC_MAINTENANCE" == "false" ]]; then
        DB_POINTS=11
        log_warn "Score: 11/15 points (DB upgrade needed)"
    else
        DB_POINTS=4
        log_error "Score: 4/15 points (critical issues)"
    fi
else
    log_error "Database connection: FAILED (timeout 10s)"
fi
echo ""

# ============================================================================
# Section 4: Redis Cache (informational, no points)
# ============================================================================

log_info "Redis Cache Health..."
echo ""

if docker exec "$CONTAINER_REDIS" redis-cli PING >/dev/null 2>&1; then
    log_info "Redis connection: OK"
    REDIS_KEYS=$(docker exec "$CONTAINER_REDIS" redis-cli DBSIZE 2>/dev/null | awk '{print $1}' || echo "0")
    REDIS_MEMORY=$(docker exec "$CONTAINER_REDIS" redis-cli INFO memory 2>/dev/null | grep "used_memory_human:" | cut -d: -f2 | tr -d '\r' || echo "unknown")
    echo "   Keys: ${REDIS_KEYS:-0}"
    echo "   Memory Used: ${REDIS_MEMORY:-unknown}"
else
    log_warn "Redis connection: FAILED"
fi
echo ""

# ============================================================================
# Section 5: Permission & ACL Health (15 points)
# ============================================================================

log_info "Permission & ACL Health Check..."
echo ""

declare -i PERM_POINTS=0
declare -i ACL_ISSUES=0

if [[ -d "$DATA_DIR" ]]; then
    if ! check_ownership "$DATA_DIR"; then
        PERM_POINTS=$((PERM_POINTS + 5))
        OWNER=$(stat -c '%U:%G' "$DATA_DIR")
        log_info "Ownership correct ($OWNER)"
    else
        log_warn "Ownership issues detected"
        ACL_ISSUES=$((ACL_ISSUES + 1))
    fi

    if ! check_acl_mask "$DATA_DIR"; then
        PERM_POINTS=$((PERM_POINTS + 5))
        log_info "ACL Mask correct ($NC_TARGET_ACL_MASK)"
    else
        log_warn "ACL Mask needs fixing (expected: $NC_TARGET_ACL_MASK)"
        ACL_ISSUES=$((ACL_ISSUES + 1))
    fi

    PERMS=$(stat -c '%a' "$DATA_DIR")
    echo "   Permissions: $PERMS"

    if [[ "$PERMS" =~ ^[12]?77[0-5]$ ]]; then
        PERM_POINTS=$((PERM_POINTS + 5))
        log_info "Permissions correct"
    else
        log_warn "Unexpected permissions: $PERMS"
        ACL_ISSUES=$((ACL_ISSUES + 1))
    fi

    if [[ $PERM_POINTS -eq 15 ]]; then
        log_info "Score: 15/15 points"
    elif [[ $PERM_POINTS -ge 10 ]]; then
        log_warn "Score: $PERM_POINTS/15 points"
    else
        log_error "Score: $PERM_POINTS/15 points"
    fi
else
    log_error "Data directory missing: $DATA_DIR"
    log_error "Score: 0/15 points"
fi
echo ""

# ============================================================================
# Section 6: Auto-Fixer Services (informational, contributes via container check)
# ============================================================================

log_info "Auto-Fixer Services Status..."
echo ""

ACL_FIXER_STATUS=$(docker inspect --format='{{.State.Health.Status}}' "$CONTAINER_ACL" 2>/dev/null || echo "missing")
PERM_FIXER_STATUS=$(docker inspect --format='{{.State.Health.Status}}' "$CONTAINER_PERM" 2>/dev/null || echo "missing")

echo "   ACL Corrector: $ACL_FIXER_STATUS"
echo "   Permission Corrector: $PERM_FIXER_STATUS"

if [[ "$ACL_FIXER_STATUS" == "healthy" && "$PERM_FIXER_STATUS" == "healthy" ]]; then
    log_info "Auto-Fixer Services: operational"
else
    log_warn "Auto-Fixer Services: degraded"
fi

# Metrics summary
if [[ -f "${METRICS_DIR}/nextcloud_acl_corrector.prom" ]]; then
    ACL_FIXES=$(grep "^nextcloud_acl_fixes_total " "${METRICS_DIR}/nextcloud_acl_corrector.prom" 2>/dev/null | awk '{print $2}')
    echo "   ACL Fixes Applied: ${ACL_FIXES:-0}"
fi
if [[ -f "${METRICS_DIR}/nextcloud_permission_corrector.prom" ]]; then
    PERM_FIXES=$(grep "^nextcloud_permission_fixes_total " "${METRICS_DIR}/nextcloud_permission_corrector.prom" 2>/dev/null | awk '{print $2}')
    echo "   Permission Fixes Applied: ${PERM_FIXES:-0}"
fi
echo ""

# ============================================================================
# Section 7: Database Optimization (informational)
# ============================================================================

log_info "Database Optimization Status..."
echo ""

# Resolve DB credentials from Nextcloud's own config — this works across
# every Nextcloud image (official, linuxserver.io, custom) because the
# app container always knows how to reach its DB.
#
# Override via env when occ is unavailable: NC_DB_USER, NC_DB_PASSWORD,
# NC_DB_NAME.
get_nc_config() {
    docker exec "$CONTAINER_APP" php occ config:system:get "$1" 2>/dev/null || echo ""
}

if docker inspect "$CONTAINER_DB" >/dev/null 2>&1; then
    DB_USER="${NC_DB_USER:-$(get_nc_config dbuser)}"
    DB_PASSWORD="${NC_DB_PASSWORD:-$(get_nc_config dbpassword)}"
    DB_NAME="${NC_DB_NAME:-$(get_nc_config dbname)}"

    DB_SIZE="unknown"
    if [[ -n "$DB_USER" && -n "$DB_PASSWORD" && -n "$DB_NAME" ]]; then
        case "$DB_TYPE" in
            mysql|mariadb)
                # Try mariadb client first (newer images), fall back to mysql.
                # MYSQL_PWD env passes the password without shell expansion.
                for client in mariadb mysql; do
                    if docker exec "$CONTAINER_DB" sh -c "command -v $client" >/dev/null 2>&1; then
                        DB_SIZE=$(docker exec -e MYSQL_PWD="$DB_PASSWORD" "$CONTAINER_DB" \
                            "$client" -u "$DB_USER" -N -B -e \
                            "SELECT CONCAT(ROUND(SUM(data_length + index_length) / 1024 / 1024, 2), ' MB')
                             FROM information_schema.TABLES WHERE table_schema = '$DB_NAME';" 2>/dev/null)
                        [[ -n "$DB_SIZE" ]] && break
                    fi
                done
                ;;
            postgres|postgresql)
                if docker exec "$CONTAINER_DB" sh -c "command -v psql" >/dev/null 2>&1; then
                    DB_SIZE=$(docker exec -e PGPASSWORD="$DB_PASSWORD" "$CONTAINER_DB" \
                        psql -U "$DB_USER" -d "$DB_NAME" -tAc \
                        "SELECT pg_size_pretty(pg_database_size('$DB_NAME'));" 2>/dev/null)
                fi
                ;;
            *)
                log_warn "Unsupported NC_DB_TYPE: $DB_TYPE (mysql, mariadb, postgres)"
                ;;
        esac
    else
        log_warn "Could not resolve DB credentials (occ unavailable? set NC_DB_USER/NC_DB_PASSWORD/NC_DB_NAME)"
    fi

    echo "   Database Size: ${DB_SIZE:-unknown}"

    MISSING_COLS=$(docker exec "$CONTAINER_APP" php occ db:add-missing-columns --dry-run 2>&1 | grep -c "Missing column" || echo 0)
    MISSING_COLS=$(echo "$MISSING_COLS" | tr -d '\n')
    echo "   Missing DB Columns: $MISSING_COLS"

    if [[ "${MISSING_COLS:-0}" -eq 0 ]]; then
        log_info "Database schema: up to date"
    else
        log_warn "Database schema: upgrade recommended"
    fi
else
    log_warn "$CONTAINER_DB not found"
fi
echo ""

# ============================================================================
# Section 8: Storage Analysis (10 points)
# ============================================================================

log_info "Storage Analysis (Nextcloud Data)..."
echo ""

STORAGE_POINTS=0

if [[ -d "$DATA_DIR" ]]; then
    TOTAL_SIZE=$(du -sh "$DATA_DIR" 2>/dev/null | awk '{print $1}') || true
    echo "   Total Size: ${TOTAL_SIZE:-unknown}"

    LV_USAGE=$(df -h "$DATA_DIR" 2>/dev/null | tail -1 | awk '{print $5}' | tr -d '%')
    echo "   Filesystem Usage: ${LV_USAGE:-unknown}%"

    if [[ -n "$LV_USAGE" ]]; then
        if [[ $LV_USAGE -lt 70 ]]; then
            STORAGE_POINTS=10
            log_info "Score: 10/10 points"
        elif [[ $LV_USAGE -lt 85 ]]; then
            STORAGE_POINTS=5
            log_warn "Score: 5/10 points (approaching limit)"
        else
            STORAGE_POINTS=0
            log_error "Score: 0/10 points (storage exhaustion risk)"
        fi
    else
        STORAGE_POINTS=5
        echo "   Score: 5/10 points (unable to determine)"
    fi
else
    log_error "Data directory not found: $DATA_DIR"
    log_error "Score: 0/10 points"
fi
echo ""

# ============================================================================
# Section 9: Cache & Thumbnails (informational)
# ============================================================================

log_info "Cache & Thumbnails Analysis..."
echo ""

shopt -s nullglob
mapfile -t APPDATA_DIRS < <(find "$DATA_DIR" -maxdepth 1 -type d -name 'appdata_*' 2>/dev/null)
shopt -u nullglob

if [[ ${#APPDATA_DIRS[@]} -gt 0 ]]; then
    APPDATA_DIR="${APPDATA_DIRS[0]}"
    THUMB_SIZE=$(du -sh "$APPDATA_DIR"/preview 2>/dev/null | awk '{print $1}' || echo "N/A")
    CSS_SIZE=$(du -sh "$APPDATA_DIR"/css 2>/dev/null | awk '{print $1}' || echo "N/A")
    JS_SIZE=$(du -sh "$APPDATA_DIR"/js 2>/dev/null | awk '{print $1}' || echo "N/A")
    echo "   Thumbnails: ${THUMB_SIZE:-N/A}"
    echo "   CSS Cache: ${CSS_SIZE:-N/A}"
    echo "   JS Cache: ${JS_SIZE:-N/A}"
else
    log_info "No appdata directory found"
fi
echo ""

# ============================================================================
# Section 10: Trashbin & Versions (informational)
# ============================================================================

log_info "Trashbin & Versions Analysis..."
echo ""

shopt -s nullglob
for user_dir in "$DATA_DIR"/*/files_trashbin; do
    if [[ -d "$user_dir" ]]; then
        user=$(basename "$(dirname "$user_dir")")
        size=$(du -sh "$user_dir" 2>/dev/null | awk '{print $1}')
        echo "   $user Trashbin: $size"
    fi
done
for user_dir in "$DATA_DIR"/*/files_versions; do
    if [[ -d "$user_dir" ]]; then
        user=$(basename "$(dirname "$user_dir")")
        size=$(du -sh "$user_dir" 2>/dev/null | awk '{print $1}')
        echo "   $user Versions: $size"
    fi
done
shopt -u nullglob
echo ""

# ============================================================================
# Section 11: Security & Compliance (10 points)
# ============================================================================

log_info "Security & Compliance Check..."
echo ""

SECURITY_POINTS=0

if docker inspect "$CONTAINER_APP" >/dev/null 2>&1; then
    OVERWRITE_PROTOCOL=$(docker exec "$CONTAINER_APP" php occ config:system:get overwriteprotocol 2>/dev/null || echo "not set")
    echo "   HTTPS Enforcement: ${OVERWRITE_PROTOCOL:-not set}"

    TRUSTED_DOMAINS=$(docker exec "$CONTAINER_APP" php occ config:system:get trusted_domains 2>/dev/null | wc -l || echo "0")
    echo "   Trusted Domains: $TRUSTED_DOMAINS"

    BRUTEFORCE=$(docker exec "$CONTAINER_APP" php occ config:app:get bruteForce enabled 2>/dev/null || echo "enabled")
    echo "   Brute-Force Protection: ${BRUTEFORCE:-enabled}"

    if [[ "$OVERWRITE_PROTOCOL" == "https" && $TRUSTED_DOMAINS -ge 2 ]]; then
        SECURITY_POINTS=10
        log_info "Score: 10/10 points"
    elif [[ "$OVERWRITE_PROTOCOL" == "https" || $TRUSTED_DOMAINS -ge 2 ]]; then
        SECURITY_POINTS=7
        log_warn "Score: 7/10 points"
    else
        SECURITY_POINTS=3
        log_error "Score: 3/10 points"
    fi
else
    log_error "$CONTAINER_APP not found"
fi
echo ""

# ============================================================================
# Section 12: Cron Jobs (10 points)
# ============================================================================

log_info "Cron Jobs & Background Tasks..."
echo ""

CRON_POINTS=0

if docker inspect "$CONTAINER_APP" >/dev/null 2>&1; then
    BG_MODE=$(docker exec "$CONTAINER_APP" php occ config:app:get core backgroundjobs_mode 2>/dev/null || echo "cron")
    echo "   Background Jobs Mode: ${BG_MODE:-cron}"

    LAST_CRON=$(docker exec "$CONTAINER_APP" php occ config:app:get core lastcron 2>/dev/null || echo "")

    if [[ -n "$LAST_CRON" ]]; then
        LAST_CRON_HUMAN=$(date -d @"$LAST_CRON" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "unknown")
        CRON_AGE_MIN=$(( ($(date +%s) - LAST_CRON) / 60 ))
        echo "   Last Cron Run: $LAST_CRON_HUMAN (${CRON_AGE_MIN} min ago)"

        if [[ $CRON_AGE_MIN -lt 10 ]]; then
            CRON_POINTS=10
            log_info "Score: 10/10 points"
        elif [[ $CRON_AGE_MIN -lt 60 ]]; then
            CRON_POINTS=5
            log_warn "Score: 5/10 points (delayed)"
        else
            CRON_POINTS=0
            log_error "Score: 0/10 points (cron broken)"
        fi
    else
        log_warn "Last Cron Run: unknown"
        CRON_POINTS=5
    fi
fi
echo ""

# ============================================================================
# Section 13: Network Connectivity (10 points)
# ============================================================================

log_info "Network Connectivity..."
echo ""

declare -i NETWORK_POINTS=0
declare -i LAN_OK=0
declare -i EXT_OK=0

if [[ -n "$LAN_URL" ]]; then
    echo "   Testing LAN: $LAN_URL"
    LAN_STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$LAN_URL" --max-time 5 2>/dev/null || echo "000")
    if [[ "$LAN_STATUS" == "200" || "$LAN_STATUS" == "301" ]]; then
        log_info "LAN Access: OK (HTTP $LAN_STATUS)"
        LAN_OK=1
    else
        log_error "LAN Access: FAILED (HTTP $LAN_STATUS)"
    fi
fi

if [[ -n "$EXT_URL" ]]; then
    echo "   Testing External: $EXT_URL"
    EXT_STATUS=$(curl -s -o /dev/null -w "%{http_code}" "$EXT_URL" --max-time 15 2>/dev/null || echo "000")
    if [[ "$EXT_STATUS" == "200" ]]; then
        log_info "External Access: OK (HTTP $EXT_STATUS)"
        EXT_OK=1
    else
        log_error "External Access: FAILED (HTTP $EXT_STATUS)"
    fi
fi

if [[ -z "$LAN_URL" && -z "$EXT_URL" ]]; then
    echo "   Skipped (NC_LAN_URL and NC_EXT_URL not configured)"
    NETWORK_POINTS=10
elif [[ $LAN_OK -eq 1 && $EXT_OK -eq 1 ]]; then
    NETWORK_POINTS=10
    log_info "Score: 10/10 points"
elif [[ $LAN_OK -eq 1 || $EXT_OK -eq 1 ]]; then
    NETWORK_POINTS=5
    log_warn "Score: 5/10 points (partial connectivity)"
else
    NETWORK_POINTS=0
    log_error "Score: 0/10 points"
fi
echo ""

# ============================================================================
# Section 14: Metrics Health (informational)
# ============================================================================

log_info "Prometheus Metrics Health..."
echo ""

METRICS_FILES=(
    "${METRICS_DIR}/nextcloud_acl_corrector.prom"
    "${METRICS_DIR}/nextcloud_permission_corrector.prom"
    "${METRICS_DIR}/nextcloud_acl_audit.prom"
)

for metric_file in "${METRICS_FILES[@]}"; do
    if [[ -f "$metric_file" ]]; then
        AGE_SECONDS=$(( $(date +%s) - $(stat -c %Y "$metric_file") ))
        log_info "$(basename "$metric_file"): exists (age: ${AGE_SECONDS}s)"
    else
        log_warn "$(basename "$metric_file"): missing"
    fi
done
echo ""

# ============================================================================
# Section 15: Overall Health
# ============================================================================

echo "=========================================="
echo "OVERALL HEALTH ASSESSMENT"
echo "=========================================="
echo ""

TOTAL_SCORE=$((HEALTH_POINTS + DB_POINTS + PERM_POINTS + STORAGE_POINTS + SECURITY_POINTS + NETWORK_POINTS + CRON_POINTS))
TOTAL_MAX=90

# Add 10 points for healthy auto-fixer services to reach 100
AUTOFIX_POINTS=0
if [[ "$ACL_FIXER_STATUS" == "healthy" ]]; then
    AUTOFIX_POINTS=$((AUTOFIX_POINTS + 5))
fi
if [[ "$PERM_FIXER_STATUS" == "healthy" ]]; then
    AUTOFIX_POINTS=$((AUTOFIX_POINTS + 5))
fi
TOTAL_SCORE=$((TOTAL_SCORE + AUTOFIX_POINTS))
TOTAL_MAX=100

echo "Health Score Breakdown:"
echo "   Containers:     $HEALTH_POINTS/20"
echo "   Database:       $DB_POINTS/15"
echo "   Permissions:    $PERM_POINTS/15"
echo "   Storage:        $STORAGE_POINTS/10"
echo "   Security:       $SECURITY_POINTS/10"
echo "   Cron Jobs:      $CRON_POINTS/10"
echo "   Network:        $NETWORK_POINTS/10"
echo "   Auto-Fixers:    $AUTOFIX_POINTS/10"
echo "   ─────────────────────────"
echo "   TOTAL:          $TOTAL_SCORE/$TOTAL_MAX"
echo ""

if [[ $TOTAL_SCORE -ge 90 ]]; then
    log_info "System Status: HEALTHY ($TOTAL_SCORE/$TOTAL_MAX)"
    EXIT_CODE=0
elif [[ $TOTAL_SCORE -ge 70 ]]; then
    log_warn "System Status: DEGRADED ($TOTAL_SCORE/$TOTAL_MAX)"
    echo ""
    echo "Recommendations:"
    [[ $ACL_ISSUES -gt 0 ]] && echo "  - Restart ACL corrector: docker restart $CONTAINER_ACL"
    [[ "${MISSING_COLS:-0}" -gt 0 ]] && echo "  - Run DB upgrade: docker exec $CONTAINER_APP php occ db:add-missing-columns"
    [[ $CRON_POINTS -lt 10 ]] && echo "  - Check cron: docker logs $CONTAINER_APP --tail 100 | grep cron"
    EXIT_CODE=1
else
    log_error "System Status: CRITICAL ($TOTAL_SCORE/$TOTAL_MAX)"
    echo ""
    echo "IMMEDIATE ACTIONS:"
    [[ $HEALTH_POINTS -lt 12 ]] && echo "  - Restart core: docker restart $CONTAINER_APP $CONTAINER_DB $CONTAINER_REDIS"
    [[ $DB_POINTS -lt 10 ]] && echo "  - Check DB: docker logs $CONTAINER_DB --tail 100"
    [[ -n "${LV_USAGE:-}" && $LV_USAGE -gt 85 ]] && echo "  - Free space: docker exec $CONTAINER_APP php occ trashbin:cleanup --all-users"
    EXIT_CODE=2
fi
echo ""
echo "=========================================="
exit "$EXIT_CODE"
