"""Each service owns one cooling header on gaming's PRIME B660-PLUS D4."""

import os
import socket
import sys
import time
from collections import deque
from pathlib import Path

CPU_FULL_TEMP = 85


def hwmon(chip):
    # Resolve the device once so renumbering cannot redirect writes to another chip.
    (device,) = (
        p.parent
        for p in Path("/sys/class/hwmon").glob("hwmon*/name")
        if p.read_text().strip() == chip
    )
    return device.resolve(strict=True)


def temperature(sensor):
    value = int(sensor.read_text()) / 1000
    if not 0 < value < 125:
        raise ValueError(f"Invalid temperature at {sensor}: {value}")
    return value


def front_demand(hotspot, cpu_average):
    # 35% at idle. The same straight ramp reaches 100% at 85°C on either sensor.
    return min(100, max(35, round(35 + (max(hotspot, cpu_average) - 40) * 65 / 45)))


def cpu_curve(temp):
    # Keep the paired P12 Pros quiet under typical gaming loads.
    if temp <= 60:
        return max(35, round(35 + (temp - 45) * 10 / 15))
    if temp <= 75:
        return round(45 + (temp - 60) * 35 / 15)
    return min(100, round(80 + (temp - 75) * 20 / (CPU_FULL_TEMP - 75)))


def cpu_demand(package, average, previous):
    # React to a hot package immediately. Both readings must cool before release.
    hysteresis = 3
    if package >= CPU_FULL_TEMP or (
        previous == 100 and package >= CPU_FULL_TEMP - hysteresis
    ):
        return 100
    rising = cpu_curve(average)
    if previous is None or rising >= previous:
        return rising
    # Hold the previous duty until the average crosses the falling curve.
    return min(previous, cpu_curve(average + hysteresis))


def control(board, channel):
    cpu = hwmon("coretemp")
    if (cpu / "temp1_label").read_text().strip() != "Package id 0":
        raise RuntimeError("Unexpected CPU sensor layout")
    if channel == 1:
        gpu = hwmon("amdgpu")
        if (gpu / "temp2_label").read_text().strip() != "junction":
            raise RuntimeError("Unexpected GPU sensor layout")

    enable = board / f"pwm{channel}_enable"
    pwm = board / f"pwm{channel}"
    if (
        int(enable.read_text()) != 5
        or int((board / f"pwm{channel}_mode").read_text()) != 1
    ):
        raise RuntimeError(f"Expected PWM{channel} in firmware Smart Fan IV mode")

    notify = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    notify.connect(os.environ["NOTIFY_SOCKET"].replace("@", "\0", 1))
    # React faster at the cooler while retaining ten seconds of smoothing at the intake.
    interval, samples = (2, 5) if channel == 1 else (1, 3)
    history = deque(maxlen=samples)
    duty = None
    while True:
        package = temperature(cpu / "temp1_input")
        history.append(package)
        average = sum(history) / len(history)
        if channel == 1:
            hot = temperature(gpu / "temp2_input")
            target = front_demand(hot, average)
            source = f"GPU hotspot {hot:.0f}°C"
        else:
            target = cpu_demand(package, average, duty)
            source = f"CPU package {package:.0f}°C"
        rpm = int((board / f"fan{channel}_input").read_text())
        full = Path("full").exists()
        if full or rpm == 0:
            target = 100

        if duty is None:
            # Record ownership before the first write so ExecStopPost can recover it.
            Path("owned").touch()
            enable.write_text("1")
        elif target < duty:
            # Slow the descent while responding immediately to rising temperatures.
            target = max(target, duty - 5)

        value = round(255 * target / 100)
        # The Nuvoton driver reports manual control at 255 as mode zero.
        if int(enable.read_text()) == 0 and value < 255:
            enable.write_text("1")
        if int(pwm.read_text()) != value:
            pwm.write_text(str(value))
        if int(enable.read_text()) not in (0, 1) or int(pwm.read_text()) != value:
            raise RuntimeError(f"PWM{channel} did not accept requested speed")

        mode = "full" if full else "auto"
        status = f"{mode}, {source}, CPU average {average:.0f}°C, PWM{channel} {target}%, {rpm} RPM"
        ready = "READY=1\n" if duty is None else ""
        notify.send(f"{ready}WATCHDOG=1\nSTATUS={status}".encode())
        duty = target
        time.sleep(interval)


if __name__ == "__main__":
    channel = {"front-fans": 1, "cpu-fans": 2}[sys.argv[1]]
    if sys.argv[2:] == ["restore"]:
        if Path("owned").exists():
            enable = hwmon("nct6798") / f"pwm{channel}_enable"
            enable.write_text("5")
            if int(enable.read_text()) != 5:
                raise RuntimeError(f"PWM{channel} firmware restoration failed")
    else:
        control(hwmon("nct6798"), channel)
