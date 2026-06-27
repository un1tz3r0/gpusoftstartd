#!/usr/bin/env bash
# install-noservice-all.sh
#
# Installs gpusoftstartd system-wide (binary + config) without setting up
# or activating any systemd service.  Use this when you want to manage the
# daemon yourself — via a custom init script, a process supervisor (runit,
# s6, supervisor, etc.), a cron job, or simply by running it in a terminal.
#
# The daemon must be run as root (or with sudo) for power-limit changes to
# succeed, unless you configure capabilities or sudoers separately.
#
# Installs to:
#   /usr/local/sbin/gpusoftstartd   daemon binary
#   /etc/gpusoftstartd.conf         configuration file

set -euo pipefail
source "$(dirname "$0")/common.sh"

DAEMON_BIN="/usr/local/sbin/gpusoftstartd"
CONFIG_DST="/etc/gpusoftstartd.conf"

# ── Preflight ──────────────────────────────────────────────────────────────
hdr "Preflight checks"
require_sudo_or_root
check_python
check_nvidia_smi

# ── Confirmation ───────────────────────────────────────────────────────────
printf '\n%b' "${_W}This will install the daemon binary and config system-wide (no service).${_N}
  Binary : $DAEMON_BIN
  Config : $CONFIG_DST
"
confirm "Proceed?"

# ── Install binary ─────────────────────────────────────────────────────────
hdr "Installing daemon binary"
sinstall "$DAEMON_PY" "$DAEMON_BIN" 755

# ── Install config ─────────────────────────────────────────────────────────
hdr "Installing configuration"
safe_config_root "$CONFIG_DST"

printf '\n%b' "${_G}Done!${_N}
Run the daemon manually (as root or with sudo):

  sudo gpusoftstartd --config $CONFIG_DST -v

Edit $CONFIG_DST to set your idle/peak watt targets and thresholds.
"
