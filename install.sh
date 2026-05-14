#!/usr/bin/env bash
# Copyright (c) 2025-2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/nextcloud-automation-toolkit
#
# Nextcloud Automation Toolkit - Installer
#
# Installs scripts to /usr/local/bin, library to /usr/local/lib,
# systemd units to /etc/systemd/system, and creates a config skeleton
# at /etc/nextcloud-automation-toolkit/.env.
#
# Usage: sudo ./install.sh [--prefix DIR] [--no-systemd]

set -uo pipefail

readonly RED='\033[0;31m'
readonly GREEN='\033[0;32m'
readonly YELLOW='\033[1;33m'
readonly BLUE='\033[0;34m'
readonly NC='\033[0m'

log()     { echo -e "${BLUE}[INFO]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*" >&2; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }

# Defaults
PREFIX=""
INSTALL_SYSTEMD=true
CONFIG_DIR="/etc/nextcloud-automation-toolkit"

usage() {
    cat <<EOF
Usage: sudo ./install.sh [OPTIONS]

Install Nextcloud Automation Toolkit system-wide.

OPTIONS:
    --prefix DIR     Install root (default: /usr/local)
    --no-systemd     Skip systemd unit installation
    --help, -h       Show this help

PATHS (with default prefix /usr/local):
    /usr/local/bin/                                Scripts
    /usr/local/lib/nextcloud-automation-toolkit/   Shared library
    /etc/systemd/system/                           systemd units
    /etc/nextcloud-automation-toolkit/.env         Configuration
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --prefix)      PREFIX="$2"; shift 2 ;;
        --no-systemd)  INSTALL_SYSTEMD=false; shift ;;
        --help|-h)     usage; exit 0 ;;
        *)             error "Unknown option: $1"; usage; exit 1 ;;
    esac
done

PREFIX="${PREFIX:-/usr/local}"
readonly BIN_DIR="${PREFIX}/bin"
readonly LIB_DIR="${PREFIX}/lib/nextcloud-automation-toolkit"
readonly SYSTEMD_DIR="/etc/systemd/system"

# ============================================================================
# Prerequisites
# ============================================================================

check_prerequisites() {
    log "Checking prerequisites..."

    if [[ $EUID -ne 0 ]]; then
        error "This installer must be run as root (sudo ./install.sh)"
        exit 1
    fi

    if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
        error "Bash 4.0+ required (found: ${BASH_VERSION})"
        exit 1
    fi
    success "Bash ${BASH_VERSION}"

    local required=("inotifywait" "setfacl" "getfacl" "chown" "chmod" "stat" "jq")
    local missing=()
    for cmd in "${required[@]}"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        error "Missing commands: ${missing[*]}"
        error "Install: apt-get install inotify-tools acl coreutils jq"
        exit 1
    fi
    success "All required commands available"

    if [[ "$INSTALL_SYSTEMD" == "true" ]] && ! command -v systemctl >/dev/null 2>&1; then
        warn "systemctl not found — use --no-systemd to skip systemd installation"
        exit 1
    fi
}

# ============================================================================
# Install
# ============================================================================

install_files() {
    local SCRIPT_DIR
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

    log "Installing library to $LIB_DIR..."
    install -d -m 0755 "$LIB_DIR"
    install -m 0644 "$SCRIPT_DIR/lib/nextcloud-permissions.sh" "$LIB_DIR/"
    success "Library installed"

    log "Installing scripts to $BIN_DIR..."
    install -d -m 0755 "$BIN_DIR"
    install -m 0755 "$SCRIPT_DIR/services/nextcloud-acl-corrector.sh" "$BIN_DIR/"
    install -m 0755 "$SCRIPT_DIR/services/nextcloud-permission-corrector.sh" "$BIN_DIR/"
    install -m 0755 "$SCRIPT_DIR/services/nextcloud-acl-audit.sh" "$BIN_DIR/"
    install -m 0755 "$SCRIPT_DIR/services/nextcloud-compose-wrapper.sh" "$BIN_DIR/"
    install -m 0755 "$SCRIPT_DIR/maintenance/nextcloud-maintenance.sh" "$BIN_DIR/"
    success "Scripts installed"

    log "Setting up config directory: $CONFIG_DIR"
    install -d -m 0750 "$CONFIG_DIR"
    if [[ ! -f "$CONFIG_DIR/.env" ]]; then
        install -m 0640 "$SCRIPT_DIR/.env.example" "$CONFIG_DIR/.env"
        warn "Created $CONFIG_DIR/.env — edit before starting services!"
    else
        log ".env already exists at $CONFIG_DIR/.env (not overwritten)"
    fi

    if [[ "$INSTALL_SYSTEMD" == "true" ]]; then
        log "Installing systemd units..."
        install -m 0644 "$SCRIPT_DIR/systemd/nextcloud-acl-corrector.service" "$SYSTEMD_DIR/"
        install -m 0644 "$SCRIPT_DIR/systemd/nextcloud-permission-corrector.service" "$SYSTEMD_DIR/"
        install -m 0644 "$SCRIPT_DIR/systemd/nextcloud-acl-audit.service" "$SYSTEMD_DIR/"
        install -m 0644 "$SCRIPT_DIR/systemd/nextcloud-acl-audit.timer" "$SYSTEMD_DIR/"
        systemctl daemon-reload
        success "systemd units installed (daemon-reloaded)"
    fi
}

print_next_steps() {
    cat <<EOF

${GREEN}=== Installation complete ===${NC}

Next steps:

1. Edit configuration:
   sudo \$EDITOR $CONFIG_DIR/.env

   At minimum, set NEXTCLOUD_DATA_DIR.

2. Test the audit script in dry-run mode:
   sudo $BIN_DIR/nextcloud-acl-audit.sh --dry-run

3. Enable the daemons:
   sudo systemctl enable --now nextcloud-acl-corrector.service
   sudo systemctl enable --now nextcloud-permission-corrector.service
   sudo systemctl enable --now nextcloud-acl-audit.timer

4. Verify:
   systemctl status nextcloud-acl-corrector
   journalctl -u nextcloud-acl-corrector -n 50

Documentation: https://github.com/fidpa/nextcloud-automation-toolkit
EOF
}

main() {
    check_prerequisites
    install_files
    print_next_steps
}

main "$@"
