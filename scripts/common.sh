#!/usr/bin/env bash
# common.sh — shared helpers sourced by every install-*.sh script.
# Not intended to be executed directly.

set -euo pipefail

# ── Terminal colours (suppressed when not a tty) ───────────────────────────
if [[ -t 1 ]]; then
    _R='\033[0;31m' _G='\033[0;32m' _Y='\033[1;33m'
    _B='\033[0;34m' _W='\033[1m'    _N='\033[0m'
else
    _R='' _G='' _Y='' _B='' _W='' _N=''
fi

say()  { printf "${_B}=>${_N} ${_W}%s${_N}\n" "$*"; }
ok()   { printf "${_G}  ✓${_N} %s\n" "$*"; }
warn() { printf "${_Y}  ⚠${_N} %s\n" "$*"; }
die()  { printf "${_R}ERROR:${_N} %s\n" "$*" >&2; exit 1; }
hdr()  { printf "\n${_W}── %s${_N}\n" "$*"; }

# ── Project paths ──────────────────────────────────────────────────────────
# BASH_SOURCE[0] is common.sh, which lives in scripts/.  One level up is the
# project root.
SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPTS_DIR")"
DAEMON_PY="$PROJECT_DIR/gpusoftstartd.py"
CONFIG_TPL="$PROJECT_DIR/gpusoftstartd.conf"

# ── Privilege helpers ──────────────────────────────────────────────────────
_SUDO=""
if [[ $EUID -ne 0 ]]; then
    _SUDO="$(command -v sudo 2>/dev/null || true)"
    [[ -z "$_SUDO" ]] && warn "Not running as root and sudo not found — some steps may fail."
fi

# Run a command with sudo when not root, directly otherwise.
sx() {
    if [[ $EUID -eq 0 ]]; then
        "$@"
    else
        $_SUDO "$@"
    fi
}

require_sudo_or_root() {
    if [[ $EUID -ne 0 && -z "$_SUDO" ]]; then
        die "This step requires root or sudo.  Re-run as root or install sudo."
    fi
}

confirm() {
    # confirm <prompt>  — skip when GPUSD_YES=1
    [[ "${GPUSD_YES:-}" == "1" ]] && return 0
    printf "${_Y}?${_N} %s [y/N] " "$*"
    read -r _ans
    [[ "$_ans" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
}

# ── Preflight checks ───────────────────────────────────────────────────────
check_nvidia_smi() {
    command -v nvidia-smi &>/dev/null \
        || die "nvidia-smi not found.  Is the NVIDIA driver installed?"
    ok "nvidia-smi: $(nvidia-smi --version 2>/dev/null | head -1)"
    NVIDIA_SMI_PATH="$(command -v nvidia-smi)"
}
NVIDIA_SMI_PATH="nvidia-smi"   # overwritten by check_nvidia_smi

check_python() {
    command -v python3 &>/dev/null || die "python3 not found."
    local ver
    ver="$(python3 -c 'import sys; print(".".join(map(str, sys.version_info[:2])))')"
    python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3,11) else 1)' \
        || die "Python 3.11+ required (found $ver). Ubuntu: sudo apt install python3.11"
    ok "Python $ver"
}

check_systemd() {
    command -v systemctl &>/dev/null || die "systemctl not found — is systemd running?"
    ok "systemd $(systemctl --version | head -1)"
}

# ── File installation ──────────────────────────────────────────────────────
# Install with sudo (system paths)
sinstall() {
    local src="$1" dst="$2" mode="${3:-644}"
    sx install -D -m "$mode" "$src" "$dst"
    ok "→ $dst"
}

# Install without sudo (user paths)
uinstall() {
    local src="$1" dst="$2" mode="${3:-644}"
    install -D -m "$mode" "$src" "$dst"
    ok "→ $dst"
}

# Copy config unless one already exists at the destination.
safe_config_root() {
    local dst="$1"
    if [[ -f "$dst" ]]; then
        warn "Config already exists at $dst — not overwritten.  Delete it to reset defaults."
    else
        sinstall "$CONFIG_TPL" "$dst" 644
    fi
}

safe_config_user() {
    local dst="$1"
    if [[ -f "$dst" ]]; then
        warn "Config already exists at $dst — not overwritten."
    else
        mkdir -p "$(dirname "$dst")"
        uinstall "$CONFIG_TPL" "$dst" 644
    fi
}

# Patch a key=value pair in a TOML file within its correct section.
# Usage: patch_config FILE KEY NEW_VALUE
# Only patches lines that are not inside a different section (best-effort).
patch_config() {
    local file="$1" key="$2" value="$3"
    if grep -qE "^${key} *= *" "$file"; then
        sed -i "s|^${key} *= *.*|${key} = ${value}|" "$file"
    else
        warn "Key '$key' not found in $file — appending."
        printf '\n%s = %s\n' "$key" "$value" >> "$file"
    fi
}

# ── Service file helpers ───────────────────────────────────────────────────
reload_and_enable() {
    local unit="$1"
    sx systemctl daemon-reload
    sx systemctl enable --now "$unit"
    ok "Service enabled and started"
}

print_service_hints() {
    local unit="$1"
    printf '\n%b' "${_W}Useful commands:${_N}
  journalctl -u ${unit} -f      # follow logs
  systemctl status ${unit}      # check status
  systemctl restart ${unit}     # restart (e.g. after config edit)
  systemctl stop ${unit}        # stop (restores idle power limit)
"
}
