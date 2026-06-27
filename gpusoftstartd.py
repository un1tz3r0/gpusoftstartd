#!/usr/bin/env python3
"""gpusoftstartd — GPU power-limit soft-start daemon.

Monitors GPU utilisation via nvidia-smi and smoothly ramps the power limit
between a low idle floor and a high peak ceiling, reducing noise and heat
when the GPU is inactive while still allowing full performance on demand.
"""

from __future__ import annotations

import asyncio
import logging
import os
import pwd
import signal
import socket
import sys
import tomllib
from dataclasses import dataclass, field
from enum import Enum, auto
from pathlib import Path
from typing import Optional

log = logging.getLogger("gpusoftstartd")

# ── default config (printed by --print-default-config) ────────────────────

DEFAULT_CONFIG = """\
[gpu]
# GPU index to control (0-based, as shown by nvidia-smi -L)
index = 0

[power]
# Power limit (watts) while idle
idle_watts = 100

# Peak power limit (watts) at full load
peak_watts = 350

# Ramp-up: number of steps × interval_s = total ramp-up duration
ramp_up_steps    = 10
ramp_up_interval = 2.0   # seconds between steps  (20 s total at defaults)

# Ramp-down: same idea, typically slower
ramp_down_steps    = 20
ramp_down_interval = 5.0  # seconds between steps  (100 s total at defaults)

[thresholds]
# Trigger ramp-up when GPU utilisation exceeds this percentage
high_pct = 20

# Begin ramp-down countdown when utilisation drops below this percentage
low_pct = 5

# Seconds utilisation must stay below low_pct before the ramp-down starts
hysteresis_s = 30.0

[processes]
# Process names that trigger ramp-up regardless of utilisation.
# Matched as case-insensitive substrings of the compute-app process name.
watch = []
# watch = ["python", "stable-diffusion", "comfyui", "ollama"]

[privileges]
# Prepend "sudo" to power-limit commands (needed when not running as root).
# Grant the running user a NOPASSWD sudoers rule for nvidia-smi:
#   <user> ALL=(root) NOPASSWD: /usr/bin/nvidia-smi
use_sudo = false

# Drop privileges to this user after setting the initial power limit.
# Only effective when starting as root.  Subsequent power-limit commands
# will automatically use sudo, so configure the sudoers rule above.
drop_to_user = ""

# Full path to the nvidia-smi binary
nvidia_smi = "nvidia-smi"
"""

# ── configuration ──────────────────────────────────────────────────────────

@dataclass
class Config:
    gpu_index: int = 0
    idle_watts: float = 100.0
    peak_watts: float = 350.0
    ramp_up_steps: int = 10
    ramp_up_interval: float = 2.0
    ramp_down_steps: int = 20
    ramp_down_interval: float = 5.0
    high_pct: int = 20
    low_pct: int = 5
    hysteresis_s: float = 30.0
    watch_processes: list[str] = field(default_factory=list)
    use_sudo: bool = False
    drop_to_user: str = ""
    nvidia_smi: str = "nvidia-smi"

    def validate(self) -> None:
        if self.idle_watts >= self.peak_watts:
            raise ValueError(
                f"idle_watts ({self.idle_watts}) must be less than peak_watts ({self.peak_watts})"
            )
        if not (0 <= self.low_pct < self.high_pct <= 100):
            raise ValueError(
                f"Need 0 ≤ low_pct ({self.low_pct}) < high_pct ({self.high_pct}) ≤ 100"
            )
        if self.ramp_up_steps < 0 or self.ramp_down_steps < 0:
            raise ValueError("Ramp step counts must be non-negative")

    @classmethod
    def from_file(cls, path: Path) -> "Config":
        with open(path, "rb") as f:
            data = tomllib.load(f)
        c = cls()
        g = data.get("gpu", {})
        c.gpu_index = int(g.get("index", c.gpu_index))

        p = data.get("power", {})
        c.idle_watts      = float(p.get("idle_watts",      c.idle_watts))
        c.peak_watts      = float(p.get("peak_watts",      c.peak_watts))
        c.ramp_up_steps   = int(p.get("ramp_up_steps",     c.ramp_up_steps))
        c.ramp_up_interval= float(p.get("ramp_up_interval",c.ramp_up_interval))
        c.ramp_down_steps = int(p.get("ramp_down_steps",   c.ramp_down_steps))
        c.ramp_down_interval= float(p.get("ramp_down_interval", c.ramp_down_interval))

        t = data.get("thresholds", {})
        c.high_pct    = int(t.get("high_pct",    c.high_pct))
        c.low_pct     = int(t.get("low_pct",     c.low_pct))
        c.hysteresis_s= float(t.get("hysteresis_s", c.hysteresis_s))

        pr = data.get("processes", {})
        c.watch_processes = list(pr.get("watch", c.watch_processes))

        priv = data.get("privileges", {})
        c.use_sudo    = bool(priv.get("use_sudo",    c.use_sudo))
        c.drop_to_user= str(priv.get("drop_to_user",c.drop_to_user))
        c.nvidia_smi  = str(priv.get("nvidia_smi",  c.nvidia_smi))
        return c


# ── state machine ──────────────────────────────────────────────────────────

class State(Enum):
    IDLE        = auto()
    RAMPING_UP  = auto()
    PEAK        = auto()
    RAMPING_DOWN= auto()


# ── systemd notify ─────────────────────────────────────────────────────────

def sd_notify(msg: str) -> None:
    """Send a status notification to systemd via $NOTIFY_SOCKET."""
    sock_path = os.environ.get("NOTIFY_SOCKET", "")
    if not sock_path:
        return
    abstract = sock_path.startswith("@")
    addr = ("\0" + sock_path[1:]) if abstract else sock_path
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as s:
            s.connect(addr)
            s.sendall(msg.encode())
    except OSError as e:
        log.debug("sd_notify failed: %s", e)


# ── daemon ─────────────────────────────────────────────────────────────────

class GPUSoftStartDaemon:
    def __init__(self, config: Config) -> None:
        self.cfg = config
        self.state = State.IDLE
        self.current_util: float = 0.0
        self.current_power_w: float = config.idle_watts
        self.watched_process_active: bool = False
        self._shutdown: asyncio.Event
        self._ramp_task: Optional[asyncio.Task] = None
        self._hysteresis_task: Optional[asyncio.Task] = None

    # ── nvidia-smi helpers ─────────────────────────────────────────────────

    def _smi_argv(self, *args: str) -> list[str]:
        cmd = [self.cfg.nvidia_smi, *args]
        return ["sudo", *cmd] if self.cfg.use_sudo else cmd

    async def _run_smi(self, *args: str) -> str:
        cmd = self._smi_argv(*args)
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        stdout, stderr = await proc.communicate()
        if proc.returncode != 0:
            raise RuntimeError(f"{' '.join(cmd)}: {stderr.decode().strip()}")
        return stdout.decode().strip()

    async def _get_power_range(self) -> tuple[float, float]:
        out = await self._run_smi(
            "--query-gpu=power.min_limit,power.max_limit",
            "--format=csv,noheader,nounits",
            "-i", str(self.cfg.gpu_index),
        )
        lo, hi = out.split(",")
        return float(lo.strip()), float(hi.strip())

    async def _set_power_limit(self, watts: float) -> None:
        log.info("[%s] power limit → %.1f W", self.state.name, watts)
        await self._run_smi("-i", str(self.cfg.gpu_index), "-pl", f"{watts:.2f}")
        self.current_power_w = watts

    # ── ramp helpers ───────────────────────────────────────────────────────

    async def _ramp(self, from_w: float, to_w: float, steps: int, interval: float) -> None:
        if steps <= 0:
            await self._set_power_limit(to_w)
            return
        step_size = (to_w - from_w) / steps
        for i in range(1, steps + 1):
            target = from_w + step_size * i
            target = max(self.cfg.idle_watts, min(self.cfg.peak_watts, target))
            await self._set_power_limit(target)
            if i < steps:
                await asyncio.sleep(interval)

    async def _cancel(self, task: Optional[asyncio.Task]) -> None:
        if task and not task.done():
            task.cancel()
            try:
                await task
            except (asyncio.CancelledError, Exception):
                pass

    # ── state transitions ──────────────────────────────────────────────────

    async def _go_ramp_up(self) -> None:
        await self._cancel(self._ramp_task)
        await self._cancel(self._hysteresis_task)
        self._hysteresis_task = None
        log.info("→ RAMPING_UP  util=%.0f%%  proc=%s",
                 self.current_util, self.watched_process_active)
        self.state = State.RAMPING_UP
        self._ramp_task = asyncio.create_task(
            self._ramp(self.current_power_w, self.cfg.peak_watts,
                       self.cfg.ramp_up_steps, self.cfg.ramp_up_interval),
            name="ramp-up",
        )

    async def _go_ramp_down(self) -> None:
        await self._cancel(self._ramp_task)
        self._hysteresis_task = None
        log.info("→ RAMPING_DOWN")
        self.state = State.RAMPING_DOWN
        self._ramp_task = asyncio.create_task(
            self._ramp(self.current_power_w, self.cfg.idle_watts,
                       self.cfg.ramp_down_steps, self.cfg.ramp_down_interval),
            name="ramp-down",
        )

    async def _hysteresis_then_ramp_down(self) -> None:
        log.debug("Hysteresis: %.0f s before ramp-down", self.cfg.hysteresis_s)
        await asyncio.sleep(self.cfg.hysteresis_s)
        if self._should_deactivate():
            await self._go_ramp_down()

    # ── predicates ─────────────────────────────────────────────────────────

    def _should_activate(self) -> bool:
        return self.current_util >= self.cfg.high_pct or self.watched_process_active

    def _should_deactivate(self) -> bool:
        return self.current_util < self.cfg.low_pct and not self.watched_process_active

    # ── monitoring tasks ───────────────────────────────────────────────────

    async def _monitor_util(self) -> None:
        """Stream GPU utilisation from nvidia-smi --query-gpu ... -l 1."""
        cmd = self._smi_argv(
            "--query-gpu=utilization.gpu,utilization.memory",
            "--format=csv,noheader,nounits",
            "-l", "1",
            "-i", str(self.cfg.gpu_index),
        )
        log.debug("Util monitor: %s", " ".join(cmd))
        proc = await asyncio.create_subprocess_exec(
            *cmd,
            stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )
        try:
            async for raw in proc.stdout:
                if self._shutdown.is_set():
                    break
                parts = raw.decode().strip().split(",")
                if len(parts) >= 2:
                    try:
                        gpu_u = float(parts[0].strip())
                        mem_u = float(parts[1].strip())
                        self.current_util = max(gpu_u, mem_u)
                        log.debug("util gpu=%.0f%% mem=%.0f%%", gpu_u, mem_u)
                    except ValueError:
                        pass
        except asyncio.CancelledError:
            pass
        finally:
            proc.terminate()
            try:
                await asyncio.wait_for(proc.wait(), timeout=5.0)
            except asyncio.TimeoutError:
                proc.kill()

    async def _monitor_processes(self) -> None:
        """Poll for watched process names on the GPU every 3 s."""
        if not self.cfg.watch_processes:
            return
        while not self._shutdown.is_set():
            try:
                out = await self._run_smi(
                    "--query-compute-apps=pid,process_name",
                    "--format=csv,noheader",
                    "-i", str(self.cfg.gpu_index),
                )
                running = {
                    line.split(",")[1].strip().lower()
                    for line in out.splitlines()
                    if "," in line
                }
                self.watched_process_active = any(
                    w.lower() in name
                    for w in self.cfg.watch_processes
                    for name in running
                )
            except Exception as e:
                log.debug("Process poll failed: %s", e)
            await asyncio.sleep(3.0)

    # ── state machine loop ─────────────────────────────────────────────────

    async def _fsm(self) -> None:
        while not self._shutdown.is_set():
            s = self.state

            if s == State.IDLE:
                if self._should_activate():
                    await self._go_ramp_up()

            elif s == State.RAMPING_UP:
                if self._ramp_task and self._ramp_task.done():
                    if (exc := self._ramp_task.exception()):
                        log.error("Ramp-up error: %s", exc)
                    self._ramp_task = None
                    log.info("→ PEAK")
                    self.state = State.PEAK
                    sd_notify("STATUS=Peak power")

            elif s == State.PEAK:
                if self._should_deactivate():
                    if self._hysteresis_task is None or self._hysteresis_task.done():
                        self._hysteresis_task = asyncio.create_task(
                            self._hysteresis_then_ramp_down(), name="hysteresis"
                        )
                else:
                    # Activity resumed — cancel any pending countdown
                    if self._hysteresis_task and not self._hysteresis_task.done():
                        await self._cancel(self._hysteresis_task)
                        self._hysteresis_task = None
                        log.debug("Hysteresis cancelled (activity resumed)")

            elif s == State.RAMPING_DOWN:
                if self._should_activate():
                    await self._go_ramp_up()
                elif self._ramp_task and self._ramp_task.done():
                    if (exc := self._ramp_task.exception()):
                        log.error("Ramp-down error: %s", exc)
                    self._ramp_task = None
                    self._hysteresis_task = None
                    log.info("→ IDLE")
                    self.state = State.IDLE
                    sd_notify("STATUS=Idle")

            await asyncio.sleep(0.5)

    # ── lifecycle ──────────────────────────────────────────────────────────

    async def run(self) -> None:
        self._shutdown = asyncio.Event()

        # Clamp configured limits to the GPU's hardware range
        try:
            min_w, max_w = await self._get_power_range()
            log.info("GPU %d hardware power range: %.0f – %.0f W",
                     self.cfg.gpu_index, min_w, max_w)
            if self.cfg.idle_watts < min_w:
                log.warning("idle_watts %.0f below GPU minimum %.0f; clamping",
                            self.cfg.idle_watts, min_w)
                self.cfg.idle_watts = min_w
            if self.cfg.peak_watts > max_w:
                log.warning("peak_watts %.0f above GPU maximum %.0f; clamping",
                            self.cfg.peak_watts, max_w)
                self.cfg.peak_watts = max_w
        except Exception as e:
            log.warning("Could not query hardware power range: %s", e)

        # Apply the idle limit before anything else
        try:
            await self._set_power_limit(self.cfg.idle_watts)
        except Exception as e:
            log.critical("Cannot set initial power limit: %s", e)
            sys.exit(1)

        # Drop privileges (root → unprivileged user) if requested.
        # Subsequent power-limit commands will use sudo.
        if self.cfg.drop_to_user:
            if os.getuid() != 0:
                log.warning("drop_to_user requires starting as root; ignoring")
            else:
                _drop_privileges(self.cfg.drop_to_user)
                self.cfg.use_sudo = True

        log.info(
            "Monitoring GPU %d  idle=%.0f W  peak=%.0f W  "
            "ramp-up=%d×%.1fs  ramp-down=%d×%.1fs  "
            "high=%d%%  low=%d%%  hyst=%.0fs",
            self.cfg.gpu_index,
            self.cfg.idle_watts, self.cfg.peak_watts,
            self.cfg.ramp_up_steps, self.cfg.ramp_up_interval,
            self.cfg.ramp_down_steps, self.cfg.ramp_down_interval,
            self.cfg.high_pct, self.cfg.low_pct, self.cfg.hysteresis_s,
        )
        sd_notify("READY=1\nSTATUS=Idle")

        tasks = [
            asyncio.create_task(self._monitor_util(),      name="util"),
            asyncio.create_task(self._monitor_processes(), name="proc"),
            asyncio.create_task(self._fsm(),               name="fsm"),
        ]
        try:
            await self._shutdown.wait()
        finally:
            for t in tasks:
                t.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    async def shutdown(self) -> None:
        if self._shutdown.is_set():
            return
        log.info("Shutting down — restoring idle power limit")
        sd_notify("STOPPING=1")
        await self._cancel(self._ramp_task)
        await self._cancel(self._hysteresis_task)
        try:
            await self._set_power_limit(self.cfg.idle_watts)
        except Exception as e:
            log.warning("Failed to restore power limit on exit: %s", e)
        self._shutdown.set()


# ── privilege helpers ──────────────────────────────────────────────────────

def _drop_privileges(username: str) -> None:
    import grp
    pw = pwd.getpwnam(username)
    supplemental = [g.gr_gid for g in grp.getgrall() if username in g.gr_mem]
    os.setgroups(supplemental)
    os.setgid(pw.pw_gid)
    os.setuid(pw.pw_uid)
    log.info("Dropped privileges → %s (uid=%d gid=%d)", username, pw.pw_uid, pw.pw_gid)


# ── entry point ────────────────────────────────────────────────────────────

def main() -> None:
    import argparse

    ap = argparse.ArgumentParser(
        description="GPU power-limit soft-start daemon",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    ap.add_argument(
        "-c", "--config",
        default="/etc/gpusoftstartd.conf",
        metavar="PATH",
        help="Config file path (default: /etc/gpusoftstartd.conf)",
    )
    ap.add_argument("-v", "--verbose", action="store_true",
                    help="Enable debug logging")
    ap.add_argument(
        "--print-default-config",
        action="store_true",
        help="Print an annotated default config to stdout and exit",
    )
    args = ap.parse_args()

    if args.print_default_config:
        print(DEFAULT_CONFIG.strip())
        sys.exit(0)

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)-8s %(name)s: %(message)s",
        stream=sys.stderr,
    )

    cfg_path = Path(args.config)
    if cfg_path.exists():
        log.debug("Loading config from %s", cfg_path)
        cfg = Config.from_file(cfg_path)
    else:
        log.info("No config at %s — using built-in defaults", cfg_path)
        cfg = Config()

    try:
        cfg.validate()
    except ValueError as e:
        log.critical("Config error: %s", e)
        sys.exit(1)

    daemon = GPUSoftStartDaemon(cfg)

    async def async_main() -> None:
        loop = asyncio.get_running_loop()
        stop = lambda: asyncio.create_task(daemon.shutdown())
        loop.add_signal_handler(signal.SIGTERM, stop)
        loop.add_signal_handler(signal.SIGINT,  stop)
        # SIGHUP: graceful exit so systemd (Restart=always) can reload config
        loop.add_signal_handler(signal.SIGHUP,  stop)
        await daemon.run()

    asyncio.run(async_main())


if __name__ == "__main__":
    main()
