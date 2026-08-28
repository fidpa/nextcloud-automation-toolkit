#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud Docker Compose Wrapper - Secrets Injection at Runtime
#
# Loads Nextcloud credentials (Redis, DB user, DB root, Admin) from a
# secret source at runtime and passes them to docker compose via the
# environment, so the compose file never references plaintext secrets.
#
# Supports two secret backends (selectable via NC_SECRETS_BACKEND):
#
#   env (default)     - Read credentials from $NC_ENV_FILE (mode 600 .env)
#   vaultwarden       - Fetch credentials from Vaultwarden via `bw` CLI
#
# Configuration via environment variables (see .env.example):
#   NC_COMPOSE_DIR             - Directory containing the compose file (required)
#   NC_COMPOSE_FILES           - Comma-separated compose files (default: docker-compose.yml)
#   NC_SECRETS_BACKEND         - "env" or "vaultwarden" (default: env)
#   NC_ENV_FILE                - Secrets .env file path (env backend)
#   NC_BW_ITEM_ADMIN           - Vaultwarden item name (admin password)
#   NC_BW_ITEM_DB_USER         - Vaultwarden item name (DB user password)
#   NC_BW_ITEM_DB_ROOT         - Vaultwarden item name (DB root password)
#   NC_BW_ITEM_REDIS           - Vaultwarden item name (Redis password)
#   NC_BW_MASTER_PASSWORD_VAR  - Env var name for bw master password
#
# Usage:
#   ./nextcloud-compose-wrapper.sh up -d
#   ./nextcloud-compose-wrapper.sh config
#   ./nextcloud-compose-wrapper.sh down

set -uo pipefail

readonly SCRIPT_VERSION="0.1.4"

log() {
    local level="$1"
    shift
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] [${level}] $*" >&2
}

log_info()  { log "INFO" "$@"; }
log_error() { log "ERROR" "$@"; }

# ============================================================================
# Backend: env file
# ============================================================================

load_from_env_file() {
    local env_file="${NC_ENV_FILE:-}"

    if [[ -z "$env_file" ]]; then
        log_error "NC_ENV_FILE not set (required for env backend)"
        return 1
    fi
    if [[ ! -f "$env_file" ]]; then
        log_error "Secrets file not found: $env_file"
        return 1
    fi

    local perms
    perms=$(stat -c '%a' "$env_file" 2>/dev/null)
    if [[ "$perms" != "600" ]] && [[ "$perms" != "400" ]]; then
        log_error "Secrets file has unsafe permissions ($perms): $env_file"
        log_error "Fix: chmod 600 $env_file"
        return 1
    fi

    log_info "Loading credentials from: $env_file"

    set -a
    # shellcheck disable=SC1090
    source "$env_file"
    set +a

    return 0
}

# ============================================================================
# Backend: Vaultwarden (Bitwarden-compatible CLI)
# ============================================================================

load_from_vaultwarden() {
    if ! command -v bw &>/dev/null; then
        log_error "Vaultwarden backend requires 'bw' CLI (https://bitwarden.com/help/cli/)"
        return 1
    fi

    local master_var="${NC_BW_MASTER_PASSWORD_VAR:-NC_BW_MASTER_PASSWORD}"
    local master_pw="${!master_var:-}"
    if [[ -z "$master_pw" ]]; then
        log_error "$master_var not set — required for vaultwarden backend"
        return 1
    fi

    if [[ -z "${BW_SESSION:-}" ]]; then
        log_info "Unlocking Vaultwarden..."
        # `bw unlock --passwordenv BW_PASSWORD` reads the password from $BW_PASSWORD.
        export BW_PASSWORD="$master_pw"
        if ! BW_SESSION=$(bw unlock --passwordenv BW_PASSWORD --raw 2>/dev/null); then
            unset BW_PASSWORD
            log_error "Failed to unlock Vaultwarden"
            return 1
        fi
        unset BW_PASSWORD
        export BW_SESSION
    fi

    log_info "Fetching credentials from Vaultwarden..."

    NEXTCLOUD_ADMIN_PASSWORD=$(bw get password "${NC_BW_ITEM_ADMIN:?NC_BW_ITEM_ADMIN required}" --raw) || return 1
    NEXTCLOUD_DB_PASSWORD=$(bw get password "${NC_BW_ITEM_DB_USER:?NC_BW_ITEM_DB_USER required}" --raw) || return 1
    NEXTCLOUD_DB_ROOT_PASSWORD=$(bw get password "${NC_BW_ITEM_DB_ROOT:?NC_BW_ITEM_DB_ROOT required}" --raw) || return 1
    NEXTCLOUD_REDIS_PASSWORD=$(bw get password "${NC_BW_ITEM_REDIS:?NC_BW_ITEM_REDIS required}" --raw) || return 1

    export NEXTCLOUD_ADMIN_PASSWORD NEXTCLOUD_DB_PASSWORD \
           NEXTCLOUD_DB_ROOT_PASSWORD NEXTCLOUD_REDIS_PASSWORD

    return 0
}

# ============================================================================
# Validate that all required secrets are populated
# ============================================================================

validate_credentials() {
    local missing=()
    [[ -z "${NEXTCLOUD_ADMIN_PASSWORD:-}" ]] && missing+=("NEXTCLOUD_ADMIN_PASSWORD")
    [[ -z "${NEXTCLOUD_DB_PASSWORD:-}" ]] && missing+=("NEXTCLOUD_DB_PASSWORD")
    [[ -z "${NEXTCLOUD_DB_ROOT_PASSWORD:-}" ]] && missing+=("NEXTCLOUD_DB_ROOT_PASSWORD")
    [[ -z "${NEXTCLOUD_REDIS_PASSWORD:-}" ]] && missing+=("NEXTCLOUD_REDIS_PASSWORD")

    if [[ ${#missing[@]} -gt 0 ]]; then
        log_error "Missing credentials: ${missing[*]}"
        return 1
    fi
    return 0
}

# ============================================================================
# Main
# ============================================================================

main() {
    log_info "Nextcloud Compose Wrapper v${SCRIPT_VERSION}"

    local backend="${NC_SECRETS_BACKEND:-env}"
    case "$backend" in
        env)         load_from_env_file || return 1 ;;
        vaultwarden) load_from_vaultwarden || return 1 ;;
        *)
            log_error "Unknown NC_SECRETS_BACKEND: $backend (expected: env|vaultwarden)"
            return 1
            ;;
    esac

    validate_credentials || return 1
    log_info "Credentials loaded (backend: $backend)"

    local compose_dir="${NC_COMPOSE_DIR:?NC_COMPOSE_DIR must be set}"
    if [[ ! -d "$compose_dir" ]]; then
        log_error "Compose directory not found: $compose_dir"
        return 1
    fi
    cd "$compose_dir" || return 1

    # Build compose -f args from comma-separated list
    local compose_files="${NC_COMPOSE_FILES:-docker-compose.yml}"
    local -a compose_args=()
    local IFS=','
    for f in $compose_files; do
        compose_args+=("-f" "$f")
    done

    log_info "Running: docker compose ${compose_args[*]} $*"
    docker compose "${compose_args[@]}" "$@"
}

main "$@"
