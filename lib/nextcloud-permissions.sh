#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud Permissions Library - Shared Permission Functions
#
# Provides permission validation and fixing functions for Nextcloud
# automation scripts. Handles ACL masks, ownership, and POSIX
# permissions in a unified, testable manner.
#
# Configuration via environment variables (see .env.example):
#   NC_TARGET_OWNER   - Target owner (e.g., "admin", "ubuntu")
#   NC_TARGET_GROUP   - Target group (default: "www-data")
#   NC_TARGET_PERM_FILE - Octal file permissions (default: 664)
#   NC_TARGET_PERM_DIR  - Octal directory permissions (default: 775)
#   NC_TARGET_ACL_MASK  - ACL mask (default: rwx)
#
# Dependencies:
#   - acl (setfacl, getfacl)
#   - coreutils (stat, chown, chmod)
#
# Sourced by: services/nextcloud-permission-corrector.sh,
#             services/nextcloud-acl-corrector.sh,
#             services/nextcloud-acl-audit.sh,
#             maintenance/nextcloud-maintenance.sh

# Prevent multiple sourcing
if [[ "${_NEXTCLOUD_PERMISSIONS_LOADED:-}" == "true" ]]; then
    return 0
fi
readonly _NEXTCLOUD_PERMISSIONS_LOADED="true"

set -uo pipefail

# ============================================================================
# Configuration
# ============================================================================

# Resolve target owner: env var > UID 1000 fallback
NC_ENV_OWNER="${NC_TARGET_OWNER:-}"
NC_ENV_GROUP="${NC_TARGET_GROUP:-www-data}"

if [[ -z "$NC_ENV_OWNER" ]]; then
    NC_ENV_OWNER=$(id -nu 1000 2>/dev/null || echo "nextcloud")
fi

readonly NC_TARGET_OWNER="$NC_ENV_OWNER"
readonly NC_TARGET_GROUP="$NC_ENV_GROUP"
readonly NC_TARGET_PERM_FILE="${NC_TARGET_PERM_FILE:-664}"
readonly NC_TARGET_PERM_DIR="${NC_TARGET_PERM_DIR:-775}"
readonly NC_TARGET_ACL_MASK="${NC_TARGET_ACL_MASK:-rwx}"

# Resolve numeric UID/GID for ownership matching
NC_TARGET_UID_OWNER=$(id -u "$NC_TARGET_OWNER" 2>/dev/null || echo 1000)
# shellcheck disable=SC2034
readonly NC_TARGET_UID_OWNER
NC_TARGET_GID_OWNER=$(id -g "$NC_TARGET_OWNER" 2>/dev/null || echo 1000)
# shellcheck disable=SC2034
readonly NC_TARGET_GID_OWNER

# Resolve www-data GID (33 on Debian/Ubuntu, may differ on other systems).
# Two-step: cut returns empty when getent fails (exit 2), so apply the
# fallback on the variable itself rather than via shell short-circuit.
NC_TARGET_GID_GROUP=$(getent group "$NC_TARGET_GROUP" 2>/dev/null | cut -d: -f3)
NC_TARGET_GID_GROUP="${NC_TARGET_GID_GROUP:-33}"
readonly NC_TARGET_GID_GROUP

# ============================================================================
# Ownership & Permission Checks
# Return 0 if needs fix, 1 if already correct or skipped
# ============================================================================

check_ownership() {
    local path="$1"

    # Skip symlinks (don't follow to target)
    [[ -L "$path" ]] && return 1
    [[ ! -e "$path" ]] && return 1

    local stat_output uid gid
    stat_output=$(stat -c '%u %g' "$path" 2>/dev/null) || return 1
    read -r uid gid <<< "$stat_output"

    # Accept any UID combined with target group (multi-user setups)
    if [[ "$gid" == "$NC_TARGET_GID_GROUP" ]]; then
        return 1
    fi

    # Pattern: user:user (same UID/GID, not target group) → needs fix
    if [[ "$uid" == "$gid" ]] && [[ "$uid" != "$NC_TARGET_GID_GROUP" ]]; then
        return 0
    fi

    # Unknown pattern → skip defensively
    return 1
}

check_permissions() {
    local path="$1"

    [[ -L "$path" ]] && return 1
    [[ ! -e "$path" ]] && return 1

    local current_perms
    current_perms=$(stat -c '%a' "$path" 2>/dev/null) || return 1

    local target_perms="$NC_TARGET_PERM_FILE"
    [[ -d "$path" ]] && target_perms="$NC_TARGET_PERM_DIR"

    [[ "$current_perms" != "$target_perms" ]] && return 0
    return 1
}

check_acl_mask() {
    local path="$1"

    [[ ! -e "$path" ]] && return 1

    local acl_output
    acl_output=$(getfacl -c "$path" 2>&1) || return 1

    local mask_line
    mask_line=$(grep "^mask::" <<< "$acl_output") || return 1

    local current_mask="${mask_line##*:}"
    [[ "$current_mask" != "$NC_TARGET_ACL_MASK" ]] && return 0
    return 1
}

# ============================================================================
# Ownership & Permission Fixes
# Return 0 on success, 1 on failure
# ============================================================================

fix_ownership() {
    local path="$1"
    chown "${NC_TARGET_OWNER}:${NC_TARGET_GROUP}" "$path" 2>/dev/null
}

fix_permissions() {
    local path="$1"

    local target_perms="$NC_TARGET_PERM_FILE"
    [[ -d "$path" ]] && target_perms="$NC_TARGET_PERM_DIR"

    chmod "$target_perms" "$path" 2>/dev/null
}

fix_acl_mask() {
    local path="$1"
    setfacl -m "m::${NC_TARGET_ACL_MASK}" "$path" 2>/dev/null
}
