# Installing gpusoftstartd

This document covers all installation methods in detail.  If you just want to get started quickly, jump to [Quick start](#quick-start).

---

## Prerequisites

| Requirement | Minimum version | Check |
|---|---|---|
| NVIDIA driver | any recent | `nvidia-smi` |
| Python | 3.11 | `python3 --version` |
| systemd | 229 (for `systemd-user` method) | `systemctl --version` |
| Linux kernel | 4.3 (for `systemd-user` method) | `uname -r` |

No Python packages are needed — `gpusoftstartd` uses only the standard library.

---

## Quick start

Clone or download this repository, then run:

```bash
./install.sh
```

An interactive menu will let you choose an installation method.  To skip the menu and run directly:

```bash
./install.sh systemd-root      # simplest — runs as root
./install.sh --help            # see all options
```

---

## Installation methods

Five methods are available, covering the most common privilege and deployment scenarios.

### 1. `systemd-root` — system service, runs as root

**Best for:** personal machines, home servers, situations where simplicity matters most.

The daemon is installed system-wide and runs as the `root` account via a systemd service that starts automatically at boot.  No sudoers rules or capability configuration is required.

**What gets installed:**

| Path | Purpose |
|---|---|
| `/usr/local/sbin/gpusoftstartd` | daemon binary |
| `/etc/gpusoftstartd.conf` | configuration file |
| `/etc/systemd/system/gpusoftstartd.service` | systemd unit |

**Run it:**

```bash
sudo ./install.sh systemd-root
# or
sudo ./scripts/install-systemd-root.sh
```

**After install:**

```bash
journalctl -u gpusoftstartd -f    # follow logs
systemctl status gpusoftstartd    # check status
```

---

### 2. `systemd-sudo` — system service, dedicated user, sudo for power limits

**Best for:** shared machines or servers where running a long-lived daemon as root is undesirable.

A dedicated system account (`gpusoftstartd`) is created.  The daemon runs as this unprivileged user, and a NOPASSWD sudoers drop-in (`/etc/sudoers.d/gpusoftstartd`) allows it to call `nvidia-smi` for power-limit changes only.  GPU monitoring queries are issued directly (the account is added to the `video` group).

**What gets installed:**

| Path | Purpose |
|---|---|
| `/usr/local/sbin/gpusoftstartd` | daemon binary |
| `/etc/gpusoftstartd.conf` | configuration (`use_sudo = true`) |
| `/etc/systemd/system/gpusoftstartd.service` | unit running as `gpusoftstartd` user |
| `/etc/sudoers.d/gpusoftstartd` | NOPASSWD rule for nvidia-smi |

**Run it:**

```bash
sudo ./install.sh systemd-sudo
# or
sudo ./scripts/install-systemd-sudo.sh
```

**After install:**

```bash
journalctl -u gpusoftstartd -f
systemctl status gpusoftstartd
```

---

### 3. `systemd-user` — system service, runs as you, Linux capabilities

**Best for:** desktop machines where you want the service to run under your own account without sudo rules, and you are comfortable with Linux capabilities.

The daemon is installed into `~/.local/bin/` and a system service unit is created that runs the process as **your user** with the `CAP_SYS_ADMIN` Linux capability granted via systemd's `AmbientCapabilities=` directive.  This is enough for `nvidia-smi` to set power limits without root UID.

Your account is also added to the `video` and `render` groups so that monitoring queries work without privilege escalation.

> **Note on groups:** The group changes take effect at your next login for interactive shells, but the systemd service picks them up immediately because systemd re-reads the group database when starting the unit.

> **Note on capabilities:** Requires Linux ≥ 4.3 and systemd ≥ 229.  Run `uname -r` and `systemctl --version` to check.  If your kernel is older, use `systemd-sudo` instead.

**What gets installed:**

| Path | Purpose |
|---|---|
| `~/.local/bin/gpusoftstartd` | daemon binary |
| `~/.config/gpusoftstartd.conf` | configuration (`use_sudo = false`) |
| `/etc/systemd/system/gpusoftstartd.service` | unit running as your user with `CAP_SYS_ADMIN` |

**Run it:**

```bash
sudo ./install.sh systemd-user
# or
sudo ./scripts/install-systemd-user.sh
```

The script detects your real username even when invoked via `sudo`.

**After install:**

```bash
journalctl -u gpusoftstartd -f
systemctl status gpusoftstartd
```

---

### 4. `noservice-all` — system-wide install, no service

**Best for:** systems that use a non-systemd init (OpenRC, runit, s6, Upstart), or when you want to supervise the daemon yourself (tmux, screen, process supervisor).

Installs the binary and config system-wide.  No service is registered or activated.  You are responsible for starting the daemon and ensuring it has root privileges (or an appropriate sudoers rule) to set power limits.

**What gets installed:**

| Path | Purpose |
|---|---|
| `/usr/local/sbin/gpusoftstartd` | daemon binary |
| `/etc/gpusoftstartd.conf` | configuration file |

**Run it:**

```bash
sudo ./install.sh noservice-all
# or
sudo ./scripts/install-noservice-all.sh
```

**Starting manually:**

```bash
# As root:
sudo gpusoftstartd --config /etc/gpusoftstartd.conf

# With verbose logging:
sudo gpusoftstartd --config /etc/gpusoftstartd.conf -v

# In the background:
sudo gpusoftstartd --config /etc/gpusoftstartd.conf &
```

---

### 5. `noservice-user` — user-local install, no service

**Best for:** trying out the daemon without any system-level changes, or installing in a user home directory on a machine where you do not have root access (you will still need `sudo nvidia-smi` or a NOPASSWD rule for power-limit changes).

Installs entirely under `~/.local/` without touching system paths.  No root access is required for the install itself.

**What gets installed:**

| Path | Purpose |
|---|---|
| `~/.local/bin/gpusoftstartd` | daemon binary |
| `~/.config/gpusoftstartd.conf` | configuration (`use_sudo = true`) |

**Run it:**

```bash
./install.sh noservice-user
# or
./scripts/install-noservice-user.sh
```

**Add `~/.local/bin` to your PATH** if it isn't already (paste into `~/.bashrc` or `~/.profile`):

```bash
export PATH="$HOME/.local/bin:$PATH"
```

**Add a NOPASSWD sudoers rule** so the daemon can set power limits unattended:

```bash
echo "$USER ALL=(root) NOPASSWD: $(command -v nvidia-smi)" \
  | sudo tee /etc/sudoers.d/gpusoftstartd-$USER
sudo chmod 440 /etc/sudoers.d/gpusoftstartd-$USER
```

**Starting manually:**

```bash
gpusoftstartd --config ~/.config/gpusoftstartd.conf -v
```

---

## install.sh reference

```
Usage: install.sh [OPTIONS] [METHOD]

Options:
  -h, --help    Show help and exit
  -l, --list    List available methods and exit
  -y, --yes     Skip all confirmation prompts

Methods:
  systemd-root    System service running as root (simplest)
  systemd-sudo    System service as 'gpusoftstartd' user, sudo for power limits
  systemd-user    System service as you, Linux capabilities — no sudo rules
  noservice-all   System-wide binary + config only (manual start)
  noservice-user  ~/.local/ binary + config only (manual start, no sudo install)
```

**Examples:**

```bash
# Interactive menu:
./install.sh

# Direct, with confirmation prompts suppressed:
sudo ./install.sh -y systemd-root

# List methods without running anything:
./install.sh --list
```

---

## Choosing a method

| Scenario | Recommended method |
|---|---|
| Personal desktop or workstation | `systemd-user` |
| Personal machine, keep it simple | `systemd-root` |
| Shared server or multi-user machine | `systemd-sudo` |
| Non-systemd init system | `noservice-all` |
| No root access / just trying it out | `noservice-user` |

---

## Configuring the daemon

Edit the config file installed by your chosen method and then restart the service (or re-run the daemon manually).

Key settings in `gpusoftstartd.conf`:

```toml
[power]
idle_watts = 100    # power limit while idle
peak_watts = 350    # power limit at full load
ramp_up_steps    = 10   # steps to ramp up  (× ramp_up_interval = total time)
ramp_up_interval = 2.0  # seconds per step up
ramp_down_steps    = 20
ramp_down_interval = 5.0

[thresholds]
high_pct     = 20   # trigger ramp-up above this GPU utilisation %
low_pct      = 5    # begin countdown to ramp-down below this %
hysteresis_s = 30   # seconds below low_pct before ramp-down starts

[processes]
# Also ramp up when these process names appear on the GPU:
watch = ["python", "ollama", "comfyui"]
```

Print the full annotated default config:

```bash
gpusoftstartd --print-default-config
```

---

## Restarting after a config change

```bash
# systemd installations:
sudo systemctl restart gpusoftstartd

# Manual / no-service installations:
pkill -f gpusoftstartd
gpusoftstartd --config <path/to/config> &
```

---

## Viewing logs

```bash
# Live log tail:
journalctl -u gpusoftstartd -f

# Last 50 lines:
journalctl -u gpusoftstartd -n 50

# Since last boot:
journalctl -u gpusoftstartd -b
```

---

## Uninstalling

### Systemd service installs

```bash
# Stop and disable the service:
sudo systemctl disable --now gpusoftstartd

# Remove files:
sudo rm -f /usr/local/sbin/gpusoftstartd
sudo rm -f /etc/gpusoftstartd.conf        # remove if you don't want to keep config
sudo rm -f /etc/systemd/system/gpusoftstartd.service
sudo rm -f /etc/sudoers.d/gpusoftstartd   # systemd-sudo only

# Remove the service user (systemd-sudo only):
sudo userdel gpusoftstartd

# Reload systemd:
sudo systemctl daemon-reload
```

### User-local installs (`systemd-user`, `noservice-user`)

```bash
# For systemd-user, stop the service first:
sudo systemctl disable --now gpusoftstartd
sudo rm -f /etc/systemd/system/gpusoftstartd.service
sudo systemctl daemon-reload

# Remove user files:
rm -f ~/.local/bin/gpusoftstartd
rm -f ~/.config/gpusoftstartd.conf
```
