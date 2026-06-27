#!/usr/bin/env bash
# install-systemd-root.sh
#
# Installs gpusoftstartd system-wide and runs it as a systemd service under
# the root account.  This is the simplest setup: no sudoers rules or Linux
# capability configuration is required.
#
# Installs to:
#   /usr/local/sbin/gpusoftstartd     daemon binary
#   /etc/gpusoftstartd.conf           configuration file
#   /etc/systemd/system/gpusoftstartd.service

set -euo pipefail
source "$(dirname "$0")/common.sh"

DAEMON_BIN="/usr/local/sbin/gpusoftstartd"
CONFIG_DST="/etc/gpusoftstartd.conf"
SERVICE_DST="/etc/systemd/system/gpusoftstartd.service"
UNIT="gpusoftstartd"

# ── Preflight ──────────────────────────────────────────────────────────────
hdr "Preflight checks"
require_sudo_or_root
check_python
check_nvidia_smi
check_systemd

# ── Confirmation ───────────────────────────────────────────────────────────
printf '\n%b' "${_W}This will install gpusoftstartd as a systemd service running as root.${_N}
  Binary  : $DAEMON_BIN
  Config  : $CONFIG_DST
  Service : $UNIT (system, auto-start at boot)
"
confirm "Proceed?"

# ── Install binary ─────────────────────────────────────────────────────────
hdr "Installing daemon binary"
sinstall "$DAEMON_PY" "$DAEMON_BIN" 755

# ── Install config ─────────────────────────────────────────────────────────
hdr "Installing configuration"
safe_config_root "$CONFIG_DST"
# use_sudo is false (we run as root); patch defensively in case user has
# a custom config with use_sudo = true from a prior install attempt.
sx sed -i 's|^use_sudo *= *true|use_sudo = false|' "$CONFIG_DST" 2>/dev/null || true

# ── Write service unit ─────────────────────────────────────────────────────
hdr "Installing systemd service"
sx tee "$SERVICE_DST" > /dev/null << EOF
[Unit]
Description=GPU Power Limit Soft-Start Daemon
After=basic.target systemd-udev-settle.service
Wants=systemd-udev-settle.service

[Service]
Type=notify
NotifyAccess=main
ExecStart=$DAEMON_BIN --config $CONFIG_DST
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=10s
TimeoutStopSec=60s
StandardOutput=journal
StandardError=journal
SyslogIdentifier=gpusoftstartd

[Install]
WantedBy=multi-user.target
EOF
ok "→ $SERVICE_DST"

# ── Enable & start ─────────────────────────────────────────────────────────
hdr "Enabling and starting service"
reload_and_enable "$UNIT"

printf '\n%b' "${_G}Done!${_N}  gpusoftstartd is running as root.\n"
print_service_hints "$UNIT"
