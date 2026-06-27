#!/usr/bin/env bash
# install-systemd-user.sh
#
# Installs gpusoftstartd under the current user's ~/.local/ prefix and runs
# it as a systemd system service that executes as YOU — no dedicated service
# account required.
#
# To allow the daemon to set power limits without sudo, the service is granted
# the Linux CAP_SYS_ADMIN capability via systemd's AmbientCapabilities
# directive.  Your account is also added to the "video" and "render" groups
# so that nvidia-smi monitoring queries work without privilege escalation.
#
# Requirements:
#   • Linux kernel ≥ 4.3   (ambient capability support)
#   • systemd ≥ 229        (AmbientCapabilities= directive)
#
# NOTE: Group membership changes take effect at your next login.  The
# service itself starts immediately (the daemon process inherits the groups
# from the unit, not from your login session).
#
# Installs to:
#   ~/.local/bin/gpusoftstartd                daemon binary
#   ~/.config/gpusoftstartd.conf              configuration file
#   /etc/systemd/system/gpusoftstartd.service (system unit, managed by root)

set -euo pipefail
source "$(dirname "$0")/common.sh"

TARGET_USER="${SUDO_USER:-$USER}"           # the real user even if run via sudo
TARGET_HOME="$(eval echo "~$TARGET_USER")" # expand correctly when sudo'd

DAEMON_BIN="$TARGET_HOME/.local/bin/gpusoftstartd"
CONFIG_DST="$TARGET_HOME/.config/gpusoftstartd.conf"
SERVICE_DST="/etc/systemd/system/gpusoftstartd.service"
UNIT="gpusoftstartd"

# ── Preflight ──────────────────────────────────────────────────────────────
hdr "Preflight checks"
require_sudo_or_root
check_python
check_nvidia_smi
check_systemd

# Check kernel / systemd support for ambient capabilities
kernel_ver=$(uname -r | cut -d. -f1-2 | tr -d '.')
if [[ "$kernel_ver" -lt 43 ]] 2>/dev/null; then
    warn "Kernel $(uname -r) may be too old for ambient capabilities (need 4.3+)."
    warn "If power-limit changes fail, consider install-systemd-sudo.sh instead."
fi

# ── Confirmation ───────────────────────────────────────────────────────────
printf '\n%b' "${_W}This will:${_N}
  • Add $TARGET_USER to groups : video, render
  • Install binary              : $DAEMON_BIN
  • Install config              : $CONFIG_DST  (use_sudo = false)
  • Install service             : $UNIT (system, runs as $TARGET_USER + CAP_SYS_ADMIN)

${_Y}A re-login is needed for group membership to apply to your interactive shell,
but the service starts immediately.${_N}
"
confirm "Proceed?"

# ── Add user to GPU groups ─────────────────────────────────────────────────
hdr "Adding $TARGET_USER to GPU groups"
for grp in video render; do
    if getent group "$grp" &>/dev/null; then
        sx usermod -aG "$grp" "$TARGET_USER"
        ok "Added $TARGET_USER → $grp"
    else
        warn "Group '$grp' not found on this system — skipping"
    fi
done

# ── Install binary ─────────────────────────────────────────────────────────
hdr "Installing daemon binary"
mkdir -p "$TARGET_HOME/.local/bin"
uinstall "$DAEMON_PY" "$DAEMON_BIN" 755
# Fix ownership in case we're running under sudo
[[ $EUID -eq 0 ]] && chown "$TARGET_USER:" "$DAEMON_BIN"

# ── Install config ─────────────────────────────────────────────────────────
hdr "Installing configuration"
safe_config_user "$CONFIG_DST"
# No sudo needed — capabilities handle power-limit writes.
patch_config "$CONFIG_DST" "use_sudo" "false"
[[ $EUID -eq 0 ]] && chown "$TARGET_USER:" "$CONFIG_DST"
ok "use_sudo = false (CAP_SYS_ADMIN granted via systemd unit)"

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
User=$TARGET_USER
Group=video
ExecStart=$DAEMON_BIN --config $CONFIG_DST
ExecReload=/bin/kill -HUP \$MAINPID

# Grant the process CAP_SYS_ADMIN so nvidia-smi can set power limits
# without running as root.  The bounding set restricts the process to
# only this capability.
AmbientCapabilities=CAP_SYS_ADMIN
CapabilityBoundingSet=CAP_SYS_ADMIN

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

printf '\n%b' "${_G}Done!${_N}  gpusoftstartd is running as $TARGET_USER with CAP_SYS_ADMIN.
${_Y}Re-login${_N} for the video/render group changes to apply to your shell.
"
print_service_hints "$UNIT"
