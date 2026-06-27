#!/usr/bin/env bash
# install.sh — gpusoftstartd installation dispatcher
#
# Presents an interactive menu of installation methods, or accepts a method
# name directly from the command line.
#
# Usage: install.sh [OPTIONS] [METHOD]
#
# See --help for details, or INSTALL.md for full documentation.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="$SCRIPT_DIR/scripts"

# ── Colour helpers (duplicated here so install.sh is self-contained) ───────
if [[ -t 1 ]]; then
    _R='\033[0;31m' _G='\033[0;32m' _Y='\033[1;33m'
    _B='\033[0;34m' _W='\033[1m'    _N='\033[0m'
else
    _R='' _G='' _Y='' _B='' _W='' _N=''
fi

die()  { printf "${_R}ERROR:${_N} %s\n" "$*" >&2; exit 1; }

# ── Method registry ────────────────────────────────────────────────────────
# Each entry: "key|short label|one-line description"
METHODS=(
    "systemd-root|systemd · root|System service running as root (simplest)"
    "systemd-sudo|systemd · dedicated user|System service as 'gpusoftstartd' user, sudo for power limits"
    "systemd-user|systemd · your user|System service as you, Linux capabilities — no sudo rules"
    "noservice-all|no service · system-wide|Install system-wide binary + config only (manual start)"
    "noservice-user|no service · user-local|Install to ~/.local/ only (manual start, no sudo needed)"
)

method_script() {
    echo "$SCRIPTS/install-${1}.sh"
}

# ── Help ───────────────────────────────────────────────────────────────────
usage() {
    printf '%b' "
${_W}gpusoftstartd — installation dispatcher${_N}

${_W}Usage:${_N}
  install.sh [OPTIONS] [METHOD]

${_W}Options:${_N}
  -h, --help    Show this help and exit
  -l, --list    List available methods and exit
  -y, --yes     Skip confirmation prompts in the chosen install script

${_W}Methods:${_N}
"
    local i=1
    for entry in "${METHODS[@]}"; do
        IFS='|' read -r key label desc <<< "$entry"
        printf "  %-18s %s\n" "$key" "$desc"
        (( i++ ))
    done
    printf '\n%b' "See ${_W}INSTALL.md${_N} for full documentation and examples.\n\n"
}

list_methods() {
    printf '\n%b' "${_W}Available installation methods:${_N}\n\n"
    local i=1
    for entry in "${METHODS[@]}"; do
        IFS='|' read -r key label desc <<< "$entry"
        printf "  %d) %-18s %s\n" "$i" "$key" "$desc"
        (( i++ ))
    done
    echo
}

# ── Interactive menu ───────────────────────────────────────────────────────
interactive_menu() {
    printf '\n%b' "${_W}┌─ gpusoftstartd — installation ─────────────────────────────────┐${_N}
"
    local i=1
    for entry in "${METHODS[@]}"; do
        IFS='|' read -r key label desc <<< "$entry"
        printf "  ${_W}%d)${_N} %-24s %s\n" "$i" "$label" "$desc"
        (( i++ ))
    done
    printf '%b' "
  ${_W}q)${_N} quit

${_W}└────────────────────────────────────────────────────────────────┘${_N}

See INSTALL.md for a full description of each method.

"
    while true; do
        printf "Choose [1-%d / q]: " "${#METHODS[@]}"
        read -r choice
        [[ "$choice" =~ ^[Qq]$ ]] && { echo "Aborted."; exit 0; }
        if [[ "$choice" =~ ^[0-9]+$ ]] \
                && (( choice >= 1 && choice <= ${#METHODS[@]} )); then
            IFS='|' read -r CHOSEN_KEY _ _ <<< "${METHODS[$((choice-1))]}"
            break
        fi
        printf '%b' "${_Y}  Enter a number between 1 and ${#METHODS[@]}, or q.${_N}\n"
    done
}

# ── Argument parsing ───────────────────────────────────────────────────────
CHOSEN_KEY=""
YES_FLAG=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)   usage; exit 0 ;;
        -l|--list)   list_methods; exit 0 ;;
        -y|--yes)    YES_FLAG=1; shift ;;
        -*)          die "Unknown option: $1  (use --help for usage)" ;;
        *)
            # Positional argument — must be a valid method key
            found=0
            for entry in "${METHODS[@]}"; do
                IFS='|' read -r key _ _ <<< "$entry"
                if [[ "$1" == "$key" ]]; then found=1; break; fi
            done
            [[ $found -eq 1 ]] || die "Unknown method: '$1'.  Run with --list to see available methods."
            CHOSEN_KEY="$1"
            shift
            ;;
    esac
done

# ── Choose method if not specified ─────────────────────────────────────────
if [[ -z "$CHOSEN_KEY" ]]; then
    interactive_menu
fi

# ── Run the chosen script ──────────────────────────────────────────────────
SCRIPT="$(method_script "$CHOSEN_KEY")"
[[ -f "$SCRIPT" ]] || die "Install script not found: $SCRIPT"
[[ -x "$SCRIPT" ]] || chmod +x "$SCRIPT"

printf '\n%b' "${_B}Running${_N} ${_W}%s${_N}\n\n" "scripts/install-${CHOSEN_KEY}.sh"

if [[ -n "$YES_FLAG" ]]; then
    GPUSD_YES=1 exec "$SCRIPT"
else
    exec "$SCRIPT"
fi
