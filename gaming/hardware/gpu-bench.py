"""Screen the gaming RX 9070 XT. Run as the desktop user with noninteractive sudo.

nix shell nixpkgs#python3 nixpkgs#vkmark nixpkgs#memtest_vulkan nixpkgs#glmark2 -c python3 gaming/hardware/gpu-bench.py stock uv40 stock
The default 4K Vulkan scene composites windows. The blur scene can trip the temperature guard.
Add --vram quick for the initial five-second report, --vram full for the standard
five-minute check of an 8 GiB allocation. Use --terrain for 4K offscreen OpenGL.
Compare stock with e.g. uv40, mem1325, w285 or uv40+mem1325. The fan curve
stays in place. Each trial restores the starting profile. A GPU hang can reset the desktop.
"""

import argparse
import csv
import math
import os
import re
import signal
import statistics
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path

from radeon import Radeon, check, read


def sudo(*args):
    return subprocess.check_output(["sudo", "-n", *args], text=True, timeout=12)


@contextmanager
def temporary_settings(card, target, args):
    initial, fans, curve, gpu = card.initial, card.fans, card.curve, card.gpu
    check(card.settings() == initial and read(curve) == fans, "Unexpected starting settings")
    check(read(gpu / "power_dpm_force_performance_level") == "auto", "Automatic boost required")
    start = int(time.time())

    def script(before, after):
        return "\n".join(f"echo {value} > {path}" for path, value in card.writes(before, after))

    restore = script(target, initial)
    shell = "/run/current-system/sw/bin/bash"
    unit = f"radeon-restore-{os.getpid()}-{time.monotonic_ns()}"
    if restore:
        # Arm an independent rollback before the first write, including partial failures.
        sudo(
            "systemd-run",
            "--quiet",
            "--collect",
            "--unit=" + unit,
            f"--on-active={385 if args.vram == 'full' else args.seconds + 45}s",
            "--timer-property=AccuracySec=1s",
            shell,
            "-ec",
            restore,
        )
    try:
        if restore:
            sudo(shell, "-ec", script(initial, target))
        observed = card.settings()
        check(observed == target, f"Driver readback: {observed}")
        yield
        check(card.settings() == target, "Settings changed under load")
    finally:
        if restore:
            sudo(shell, "-ec", restore)
            observed = card.settings()
            check(observed == initial, f"Restore failed: {observed}")
            sudo("systemctl", "stop", unit + ".timer")
        check(read(curve) == fans, "Fan curve changed")

    faults = sudo("journalctl", "-k", "-b", "--since", f"@{start}", "--no-pager", "-q")
    check(
        not re.search(
            r"GPU reset|ring \S+ timeout|GPU fault|page fault|amdgpu.*RAS:.*error", faults, re.IGNORECASE
        ),
        "Kernel GPU fault during trial",
    )


def measure(card, folder, args):
    gpu, hw = card.gpu, card.hw
    seconds, vram = args.seconds, args.vram
    env = dict(os.environ, MANGOHUD="0")
    log = folder / "run.log"
    if vram:
        check(int(read(gpu / "mem_info_vram_used")) < 6 * 2**30, "Insufficient free VRAM")
        env["VK_DRIVER_FILES"] = "/run/opengl-driver/share/vulkan/icd.d/radeon_icd.x86_64.json"
        cmd = ["memtest_vulkan", "0", str(8 * 2**30)]
    elif args.terrain:
        cmd = [
            "glmark2-wayland",
            "--off-screen",
            "--frame-end",
            "none",
            "--size",
            "3840x2160",
            "-b",
            f"terrain:duration={seconds}",
        ]
    else:
        # Only vkmark should get the HUD. Stop recording before the scene
        # ends so MangoHud flushes the frame log while the process is alive.
        compositor = [
            "gamescope",
            "--backend",
            "headless",
            "-w",
            "3840",
            "-h",
            "2160",
            "-W",
            "3840",
            "-H",
            "2160",
            "-r",
            "1000",
            "--",
        ]
        benchmark = ["mangohud", "vkmark", "--winsys", "xcb", "-s", "3840x2160", "-p", "immediate", "-b"]
        scene = "effect2d:kernel=blur" if args.blur else "desktop:windows=16:window-size=0.5"
        cmd = [
            *compositor,
            "env",
            "MANGOHUD_CONFIGFILE=/dev/null",
            "MANGOHUD=1",
            f"MANGOHUD_CONFIG=fps,autostart_log=3,log_duration={seconds},log_interval=0,output_folder={folder}",
            *benchmark,
            f"{scene}:duration={seconds + 5}",
        ]

    samples = []
    start = time.monotonic()
    with log.open("w") as output, (folder / "sensors.csv").open("w") as sensors:
        writer = csv.writer(sensors)
        writer.writerow(
            ["seconds", "busy_pct", "watts", "hotspot_C", "memory_C", "rpm", "core_MHz", "memory_MHz"]
        )
        process = subprocess.Popen(
            cmd, env=env, cwd=folder, stdout=output, stderr=subprocess.STDOUT, start_new_session=True
        )
        try:
            while process.poll() is None:
                elapsed = time.monotonic() - start
                check(elapsed < (350 if vram == "full" else seconds + 18), "Benchmark timeout")
                busy = int(read(gpu / "gpu_busy_percent"))
                power, hot, mem, rpm, core, clock = [
                    int(read(hw / name))
                    for name in (
                        "power1_average",
                        "temp2_input",
                        "temp3_input",
                        "fan1_input",
                        "freq1_input",
                        "freq2_input",
                    )
                ]
                row = (elapsed, busy, power / 1e6, hot / 1000, mem / 1000, rpm, core / 1e6, clock / 1e6)
                writer.writerow(row)
                sensors.flush()
                samples.append(row)
                check(hot < 99000 and mem < 98000, f"Temperature guard: {row}")
                if vram:
                    progress = read(log)
                    if memory_complete(progress, vram):
                        break
                time.sleep(0.4)
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGINT)
                try:
                    process.wait(timeout=4)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait(timeout=3)

    report = read(log)
    check("AMD Radeon RX 9070 XT" in report, "Wrong renderer")
    if vram:
        check(memory_complete(report, vram), "Incomplete memory check")
        checks = re.findall(r"Passed\s+([\d.]+) seconds.*checked:\s*([\d.]+)GB\s+([\d.]+)GB/sec", report)
        speeds = [
            float(rate) for duration, volume, rate in checks if float(duration) >= 5 and float(volume) > 0
        ]
        check(speeds, "No completed memory checks")
        return [
            len(speeds),
            statistics.median(speeds),
            max(s[3] for s in samples),
            max(s[4] for s in samples),
            statistics.median(s[7] for s in samples),
        ]

    check(process.returncode == 0, f"Benchmark failed, see {log}")
    loaded = [s for s in samples if s[0] >= 3 and s[1] >= 90]
    check(len(loaded) >= seconds, "Too few samples under load")
    telemetry = [
        statistics.mean(s[2] for s in loaded),
        max(s[3] for s in samples),
        max(s[4] for s in samples),
        max(s[5] for s in samples),
        statistics.median(s[6] for s in loaded),
        statistics.median(s[7] for s in loaded),
        max(s[7] for s in loaded),
    ]
    if args.terrain:
        match = re.search(r"\[terrain\].*?FPS: (\d+)", report)
        check(match and "3840x2160" in report, "Incomplete terrain benchmark")
        return [int(match[1]), *telemetry]

    check("vkmark Score:" in report, "Incomplete vkmark benchmark")
    (frames,) = [p for p in folder.glob("vkmark_*.csv") if not p.name.endswith("_summary.csv")]
    return [*frame_stats(frames, seconds), *telemetry]


def memory_complete(report, mode):
    # The standard test continues indefinitely after reporting success.
    check(not re.search(r"ERROR|fail|mismatch", report, re.IGNORECASE), "Memory test error")
    if mode == "quick":
        return bool(re.search(r"Passed\s+5\.\d+ seconds.*checked:", report))
    return "Standard 5-minute test PASSed!" in report


def frame_stats(frames, seconds):
    with frames.open() as f:
        next(f)
        check("RX 9070 XT" in next(f), "Wrong MangoHud device")
        rows = list(csv.DictReader(f))
    timings = sorted(float(r["frametime"]) for r in rows)
    n = len(timings)
    check(n >= 1000 and timings[0] > 0 and math.isfinite(timings[-1]), "Missing frame data")
    duration = int(rows[-1]["elapsed"]) / 1e9
    check(
        abs(duration - seconds) < 0.2 and abs(sum(timings) - duration * 1000) < 200,
        "Incomplete MangoHud recording",
    )
    # Reciprocal of the mean duration of the slowest fraction of frames.
    lows = [1000 / statistics.mean(timings[-math.ceil(n * fraction) :]) for fraction in (0.01, 0.001)]
    return [n, 1000 / statistics.mean(timings), *lows]


def compare(results):
    with results.open() as f:
        rows = list(csv.DictReader(f))
    baseline = [row for row in rows if row["profile"] == "stock"]
    if len(baseline) < 2:
        return

    # Flag changes outside the observed stock range, without inferring
    # statistical significance from a short sweep.
    lines = []
    for metric in ("fps", "low1", "low0.1", "checked_GB_per_s"):
        if metric not in baseline[0]:
            continue
        values = [float(row[metric]) for row in baseline]
        reference = statistics.median(values)
        lines.append(f"{metric} stock median {reference:.2f} (range {min(values):.2f}–{max(values):.2f})")
        for name in dict.fromkeys(row["profile"] for row in rows if row["profile"] != "stock"):
            trials = [float(r[metric]) for r in rows if r["profile"] == name]
            median = statistics.median(trials)
            status = "within stock range"
            if median < min(values):
                status = "below stock range"
            if median > max(values):
                status = "above stock range"
            lines.append(f"  {name} n={len(trials)} {median:.2f} ({median / reference - 1:+.2%}, {status})")
    summary = "\n".join(lines)
    results.with_name("comparison.txt").write_text(summary + "\n")
    print(summary)


def main():
    # Unwind the benchmark and hardware contexts on ordinary termination.
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    signal.signal(signal.SIGHUP, signal.default_int_handler)
    profiles = {
        "stock": (0, 0),
        **{f"uv{mv}": (0, -mv) for mv in range(40, 101, 10)},
        "uv75": (0, -75),
        "mem1300": (1, 1300),
        "mem1325": (1, 1325),
        "mem1350": (1, 1350),
        "w285": (2, 285000000),
        "w300": (2, 300000000),
        "w340": (2, 340000000),
    }
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--seconds", type=int, default=8, choices=range(5, 61), metavar="5-60")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--terrain", action="store_true")
    mode.add_argument(
        "--blur", action="store_true", help="Use the more thermally demanding Vulkan blur scene"
    )
    mode.add_argument("--vram", choices=["quick", "full"])
    parser.add_argument("profiles", nargs="+", help=", ".join(profiles))
    args = parser.parse_args()
    for name in args.profiles:
        parts = name.split("+")
        if any(part not in profiles for part in parts):
            parser.error(f"Unknown profile: {name}")
        if len({profiles[part][0] for part in parts}) != len(parts) or ("stock" in parts and len(parts) > 1):
            parser.error(f"Conflicting settings: {name}")

    root = Path.home() / ".cache" / "radeon-bench"
    root.mkdir(exist_ok=True)
    card = Radeon()
    run = Path(tempfile.mkdtemp(prefix=time.strftime("%Y%m%d-%H%M%S-"), dir=root))
    print(run, flush=True)
    (run / "arguments.txt").write_text(" ".join(sys.argv[1:]) + "\n")
    sudo("true")
    with (run / "results.csv").open("w") as output:
        writer = csv.writer(output)
        if args.vram:
            writer.writerow(
                ["profile", "check_intervals", "checked_GB_per_s", "hotspot_C", "memory_C", "memory_MHz"]
            )
        else:
            metrics = ["fps"] if args.terrain else ["frames", "fps", "low1", "low0.1"]
            writer.writerow(
                [
                    "profile",
                    *metrics,
                    "watts",
                    "hotspot_C",
                    "memory_C",
                    "rpm",
                    "core_MHz",
                    "memory_MHz",
                    "peak_memory_MHz",
                ]
            )
        for index, name in enumerate(args.profiles):
            target = list(card.stock)
            for part in name.split("+"):
                field, value = profiles[part]
                target[field] = value
            folder = run / f"{index:02}-{name}"
            folder.mkdir()
            print(time.strftime("%T"), name, target, flush=True)
            with temporary_settings(card, tuple(target), args):
                result = measure(card, folder, args)
            # Only the memory check sustains the highest memory state. Verify
            # that a rendering run reached the requested ceiling at least once.
            if args.vram or target[1] != card.stock[1]:
                check(abs(result[-1] - target[1]) < 12, f"Expected memory clock not observed: {result[-1]}")
            row = [name, *[round(x, 3) for x in result]]
            print(row, flush=True)
            writer.writerow(row)
            output.flush()
            if index + 1 < len(args.profiles):
                time.sleep(2)
    compare(run / "results.csv")


if __name__ == "__main__":
    main()
