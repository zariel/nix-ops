"""Select an ASUS RX 9070 XT profile until the next boot. Keep the custom fan curve."""

import argparse
import fcntl
import os
import re
import sys
from pathlib import Path


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def read(path):
    return path.read_text().strip()


class Radeon:
    def __init__(self, *, readonly=False):
        devices = [
            p
            for p in Path("/sys/bus/pci/drivers/amdgpu").glob("*:*")
            if "PCI_SUBSYS_ID=1043:061A" in read(p / "uevent").splitlines()
        ]
        check(len(devices) == 1, "Expected one ASUS RX 9070 XT (1043:061A)")
        (gpu,) = devices
        (hw,) = (gpu / "hwmon").glob("hwmon*")
        cap, od = hw / "power1_cap", gpu / "pp_od_clk_voltage"
        if not readonly:
            # Hold the same device lock across a profile change or an entire benchmark.
            self._lock = od.open()
            try:
                fcntl.flock(self._lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError("Another GPU profile change or benchmark is running") from None
        curve = gpu / "gpu_od/fan_ctrl/fan_curve"
        fans = read(curve)
        stock = (0, 1259, int(read(hw / "power1_cap_default")))
        check(stock[2] == 317000000 and "OD_SCLK_OFFSET:\n0Mhz" in read(od), "Unexpected board defaults")
        self.gpu, self.hw = gpu, hw
        self.od, self.cap, self.curve = od, cap, curve
        self.fans, self.stock = fans, stock
        self.initial = self.settings()

    def settings(self):
        text = read(self.od)
        offset = re.search(r"OD_VDDGFX_OFFSET:\s*(-?\d+)mV", text)
        memory = re.search(r"OD_MCLK:\s*0:.*\n1: (\d+)MHz", text)
        check(offset and memory, "Cannot read the voltage offset and memory limit")
        return int(offset[1]), int(memory[1]), int(read(self.cap))

    def writes(self, before, after):
        od, cap = self.od, self.cap
        # Only write fields that change. A global OverDrive reset can
        # discard the independent fan curve. Commit all staged OD writes together.
        if before[0] != after[0]:
            yield od, f"vo {after[0]}"
        if before[1] != after[1]:
            yield od, f"m 1 {after[1]}"
        if before[:2] != after[:2]:
            yield od, "c"
        if before[2] != after[2]:
            yield cap, str(after[2])

    def apply(self, target):
        check(read(self.gpu / "power_dpm_force_performance_level") == "auto", "Automatic boost required")
        try:
            for path, value in self.writes(self.initial, target):
                path.write_text(value + "\n")
            observed = self.settings()
            check(observed == target, f"Unexpected driver readback {observed}")
            check(read(self.curve) == self.fans, "Fan curve changed")
            return observed
        except BaseException:
            # Reverse the requested changes even if the driver only staged them.
            for path, value in self.writes(target, self.initial):
                path.write_text(value + "\n")
            check(self.settings() == self.initial, "Failed to restore original GPU settings")
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", nargs="?", default="status", choices=["status", "stock", "1325", "1350"])
    mode = parser.parse_args().mode
    if mode != "status" and os.geteuid():
        parser.error(f"Use sudo gpu-profile {mode} to change settings")

    card = Radeon(readonly=mode == "status")
    profiles = {
        "stock": card.stock,
        "1325": (-90, 1325, 340000000),
        "1350": (-90, 1350, 340000000),
    }
    current = card.initial if mode == "status" else card.apply(profiles[mode])
    name = next((key for key, values in profiles.items() if current == values), "custom")
    mv, mhz, microwatts = current
    print(f"{name} | {microwatts / 1e6:g} W limit | {mv} mV offset | {mhz} MHz VRAM limit")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(f"gpu-profile: {error}")
