#!/usr/bin/env bash
# install-noservice-user.sh
#
# Installs gpusoftstartd into the current user's home directory without
# touching system paths or activating any systemd service.  No sudo is
# required for the install itself.
#
# Power-limit changes require privilege (root, sudo, or CAP_SYS_ADMIN).
# The default config is set to use_sudo = true so that "sudo nvidia-smi -pl"
# is used automatically; you will need a NOPASSWD sudoers rule for this to
# work unattended:
#
#   echo "$USER ALL=(root) NOPASSWD: $(command -v nvidia-smi)" \
#     | sudo tee /etc/sudoers.d/gpusoftstartd-$USER
#
# Installs to:
#   ~/.local/bin/gpusoftstartd     daemon binary
#   ~/.config/gpusoftstartd.conf   configuration file

set -euo pipefail
source "$(dirname "$0")/common.sh"

DAEMON_BIN="$HOME/.local/bin/gpusoftstartd"
CONFIG_DST="$HOME/.config/gpusoftstartd.conf"

# ── Preflight ──────────────────────────────────────────────────────────────
hdr "Preflight checks"
check_python
check_nvidia_smi

# ── Confirmation ───────────────────────────────────────────────────────────
printf '\n%b' "${_W}This will install the daemon binary and config into your home directory.${_N}
  Binary : $DAEMON_BIN
  Config : $CONFIG_DST  (use_sudo = true)
"
confirm "Proceed?"

# ── Install binary ─────────────────────────────────────────────────────────
hdr "Installing daemon binary"
mkdir -p "$HOME/.local/bin"
uinstall "$DAEMON_PY" "$DAEMON_BIN" 755

# ── Install config ─────────────────────────────────────────────────────────
hdr "Installing configuration"
safe_config_user "$CONFIG_DST"
patch_config "$CONFIG_DST" "use_sudo" "true"
patch_config "$CONFIG_DST" "nvidia_smi" "\"$NVIDIA_SMI_PATH\""

# ── PATH hint ─────────────────────────────────────────────────────────────
printf '\n%b' "${_G}Done!${_N}
"
if ! echo "$PATH" | grep -q "$HOME/.local/bin"; then
    printf '%b' "${_Y}  ⚠${_N} ~/.local/bin is not in your PATH.
  Add this to ~/.bashrc or ~/.profile and then re-login:

    export PATH=\"\$HOME/.local/bin:\$PATH\"

"
fi

printf '%b' "Run the daemon (power-limit changes go through sudo):

  gpusoftstartd --config $CONFIG_DST -v

For unattended use, add a NOPASSWD sudoers rule:

  echo \"$USER ALL=(root) NOPASSWD: $NVIDIA_SMI_PATH\" \\
    | sudo tee /etc/sudoers.d/gpusoftstartd-$USER
  sudo chmod 440 /etc/sudoers.d/gpusoftstartd-$USER

"
