# gpusoftstartd

A daemon that smoothly ramps an NVIDIA GPU's power limit up from a low idle floor to a high peak ceiling when load is detected, then ramps it back down when the GPU goes idle again.

## Why this exists

Older or lower-rated PSUs have current-limit protection that triggers when a large inrush of current is drawn in a very short time.  A modern GPU running an idle desktop at 30–50 W can spike to its full TDP in milliseconds the moment a training job or inference workload starts — a jump that can look like a short circuit to the PSU's over-current protection and cause it to shut down or reset the system.

**gpusoftstartd** solves this by keeping the GPU capped at a safe idle power limit and then stepping the limit up gradually over a configurable ramp period (e.g. 20 seconds) as load is detected.  By the time the GPU is drawing full power, the PSU has had time to stabilise and the current draw has risen slowly enough to stay within the protection threshold.

The practical effect is that you can run a GPU at a power limit that would normally knock out a weak PSU — because the PSU never sees the sudden inrush, only a smooth ramp.

## How it works

```
  Power
  limit
    │
350W┤          ╭────────────────────╮
    │         /                      \
    │        /  ramp-up               \  ramp-down
    │       /   (configurable steps)   \ (configurable steps)
    │      /                            \
100W┤─────╯                              ╰──────────────
    │
    └──────────────────────────────────────────────────▶ time
         idle   │ GPU busy                    │ idle
                │ util > high_pct             │ util < low_pct
                │                             │ for hysteresis_s seconds
```

1. **Idle** — GPU power limit is held at `idle_watts`.  nvidia-smi is polled every second.
2. **Ramp-up** — when GPU utilisation exceeds `high_pct` (or a watched process name appears), the power limit is stepped up to `peak_watts` over `ramp_up_steps × ramp_up_interval` seconds.
3. **Peak** — the limit holds at `peak_watts` until utilisation drops below `low_pct`.
4. **Hysteresis** — a configurable countdown (`hysteresis_s`) must expire before the ramp-down begins, so brief idle gaps between batches don't trigger a full cycle.
5. **Ramp-down** — the limit is stepped back down to `idle_watts`.  If load reappears mid-ramp, the direction reverses immediately.

The daemon is an asyncio Python process.  It spawns `nvidia-smi` as a streaming subprocess for monitoring and issues `nvidia-smi -pl` commands for power-limit changes.

## Requirements

- Linux with NVIDIA driver installed (`nvidia-smi` in PATH)
- Python 3.11+ (uses `tomllib` from the standard library)
- systemd (optional — see [installation methods](#installation))

No third-party Python packages required.

## Installation

```bash
git clone https://github.com/un1tz3r0/gpusoftstartd
cd gpusoftstartd
./install.sh
```

An interactive menu lets you choose from five installation methods:

| Method | What it does |
|---|---|
| `systemd-root` | System service running as root — simplest |
| `systemd-sudo` | System service as a dedicated `gpusoftstartd` user, sudo for power limits |
| `systemd-user` | System service as **you**, Linux `CAP_SYS_ADMIN` capability — no sudo rules |
| `noservice-all` | System-wide binary + config only, no service (manual start) |
| `noservice-user` | `~/.local/` install only, no service, no root needed |

```bash
# Run a specific method directly:
sudo ./install.sh -y systemd-root

# See full documentation:
./install.sh --help
```

See [INSTALL.md](INSTALL.md) for detailed step-by-step instructions, a method comparison table, and uninstall instructions.

## Configuration

The default config (`/etc/gpusoftstartd.conf` or `~/.config/gpusoftstartd.conf`) is a TOML file:

```toml
[gpu]
index = 0           # GPU to control (nvidia-smi -L to list)

[power]
idle_watts = 100    # power cap while idle
peak_watts = 350    # power cap at full load
ramp_up_steps    = 10    # number of steps to reach peak
ramp_up_interval = 2.0   # seconds between steps  →  20 s total ramp-up
ramp_down_steps    = 20
ramp_down_interval = 5.0  # →  100 s total ramp-down

[thresholds]
high_pct     = 20   # ramp up when GPU util exceeds this %
low_pct      = 5    # begin ramp-down countdown when util drops below this %
hysteresis_s = 30   # seconds util must stay low before ramp-down starts

[processes]
# Also trigger ramp-up when these process names appear on the GPU:
watch = ["python", "ollama", "comfyui"]

[privileges]
use_sudo     = false   # set true when not running as root
drop_to_user = ""      # drop privileges to this user after startup
nvidia_smi   = "nvidia-smi"
```

Print the full annotated default config:

```bash
gpusoftstartd --print-default-config
```

After editing the config, restart the service:

```bash
sudo systemctl restart gpusoftstartd
```

## Usage (no service)

```bash
# Run in the foreground with verbose logging:
sudo gpusoftstartd --config /etc/gpusoftstartd.conf -v

# Run with a custom config:
gpusoftstartd -c ~/.config/gpusoftstartd.conf -v
```

## Monitoring

```bash
journalctl -u gpusoftstartd -f        # live log stream
systemctl status gpusoftstartd        # current status and recent log lines
```

Example log output during a ramp-up event:

```
Jun 26 10:40:23 host gpusoftstartd[1234]: Monitoring GPU 0  idle=100 W  peak=350 W  ramp-up=10×2.0s  ramp-down=20×5.0s  high=20%  low=5%  hyst=30s
Jun 26 10:40:24 host gpusoftstartd[1234]: → RAMPING_UP  util=42%  proc=False
Jun 26 10:40:24 host gpusoftstartd[1234]: [RAMPING_UP] power limit → 125.0 W
Jun 26 10:40:26 host gpusoftstartd[1234]: [RAMPING_UP] power limit → 150.0 W
Jun 26 10:40:28 host gpusoftstartd[1234]: [RAMPING_UP] power limit → 175.0 W
...
Jun 26 10:40:44 host gpusoftstartd[1234]: → PEAK
```

## Signals

| Signal | Effect |
|---|---|
| `SIGTERM` | Graceful shutdown — restores idle power limit before exiting |
| `SIGINT` | Same as SIGTERM |
| `SIGHUP` | Graceful exit (systemd restarts the service, picking up any config changes) |

## License

MIT
