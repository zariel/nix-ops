from shlex import quote
from time import monotonic
from typing import Any, Callable

from test_driver.machine import QemuMachine

# The gateway's VIPs and the devices that carry them on the gateway and on the backup.
GATEWAY_VIPS = (("bond0.20", "10.1.2.1/24"), ("bond0.10", "10.1.1.1/24"))
BACKUP_VIPS = (("trusted", "10.1.2.1/24"), ("servers", "10.1.1.1/24"))

# -n stops ssh from reading the driver's next command from stdin.
ssh_options = "-n -F /dev/null -i /etc/test-ssh-key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=5"


def add_trusted_client(lan: QemuMachine) -> None:
    # Guarantees a Trusted client at 10.1.2.10 with its default route via the gateway VIP, in its own namespace.
    lan.succeed(
        "ip netns add trusted; ip link add peer link eth1 type vlan id 20; ip link set peer netns trusted; ip -n trusted link set lo up; ip -n trusted link set peer up; ip -n trusted addr add 10.1.2.10/24 dev peer; ip -n trusted route add default via 10.1.2.1"
    )


def administrable(lan: QemuMachine) -> None:
    # Guarantees chris can run sudo as root over SSH through both Trusted and the out-of-band port.
    lan.succeed(
        f"ip netns exec trusted timeout 30 ssh {ssh_options} chris@10.1.2.5 'sudo -n id -u | grep -x 0'"
    )
    lan.succeed(f"timeout 30 ssh {ssh_options} chris@10.1.254.50 'sudo -n id -u | grep -x 0'")


def invocation_ids(m: QemuMachine, units: list[str]) -> dict[str, str]:
    # Maps each unit to its InvocationID, which changes only when the unit is restarted.
    return {
        unit: m.succeed(f"systemctl show {unit} -p InvocationID --value").strip()
        for unit in units
    }


def _address_count_command(device: str, cidr: str) -> str:
    # Shell command printing how many lines of the device carry inet cidr; 0 when the device is absent.
    return f"ip -4 addr show dev {device} 2>/dev/null | grep -cF 'inet {cidr}'"


def vip_count(m: QemuMachine, device: str, cidr: str) -> int:
    # Guarantees an integer count of cidr addresses on device, so a missing address reads as 0.
    _, output = m.execute(_address_count_command(device, cidr))
    return int(output.strip())


def wait_vips(gw: QemuMachine, present: bool = True, timeout: int = 120) -> None:
    # Guarantees each gateway VIP is on its device exactly once when present, or on none when not present; raises with the counts on timeout.
    command = "; ".join(
        _address_count_command(device, cidr) for device, cidr in GATEWAY_VIPS
    )
    expected = ["1" if present else "0"] * len(GATEWAY_VIPS)
    wait_output(gw, command, lambda output: output.split() == expected, timeout)


def backup_vips(backup: QemuMachine) -> bool:
    # Reports whether the backup holds both gateway VIPs on its Trusted and servers devices.
    return all(
        vip_count(backup, device, cidr) > 0 for device, cidr in BACKUP_VIPS
    )


def gateway_vips(gw: QemuMachine) -> bool:
    # Reports whether the gateway holds both of its VIPs on bond0.20 and bond0.10.
    return all(vip_count(gw, device, cidr) > 0 for device, cidr in GATEWAY_VIPS)


def wait_vrrp_standby(backup: QemuMachine, timeout: int = 60) -> None:
    # Guarantees the backup's VRRP startup delay has completed and the backup holds neither VIP.
    backup.wait_until_succeeds(
        "journalctl -b -u keepalived --no-pager -o cat | grep -F 'Delayed start completed'",
        timeout=timeout,
    )
    assert not backup_vips(backup), "standby backup holds a gateway VIP"


def wait_gateway_ready(gw: QemuMachine, timeout: int = 300) -> None:
    # Guarantees the gateway's own readiness unit is active, so test steps follow the product's ordering.
    # Tests that deliberately keep the firewall failing wait for sshd only.
    gw.wait_for_unit("sshd.service")
    gw.wait_until_succeeds("systemctl is-active gateway-boot-ready.service", timeout=timeout)


def unit_state(m: QemuMachine, unit: str) -> str:
    # Returns the unit's ActiveState, stripped of the trailing newline.
    return m.succeed(f"systemctl show -p ActiveState --value {unit}").strip()


def poweroff_nowait(m: QemuMachine) -> None:
    # Starts poweroff without waiting for it, since the VM stops before the command could report back.
    m.execute("systemctl poweroff --no-block", check_return=False, check_output=False)


def journal_cursor(m: QemuMachine, unit: str) -> str:
    # Returns the journal position after which a later read sees only what is logged from now on.
    return (
        m.succeed(f"journalctl -u {unit} -n 0 --show-cursor --no-pager")
        .strip()
        .split("cursor: ")[-1]
    )


def journal_since(m: QemuMachine, unit: str, cursor: str) -> str:
    # Returns the unit's journal after the given cursor, with the cursor quoted for the shell.
    return m.succeed(
        f"journalctl -u {unit} --after-cursor {quote(cursor)} --no-pager"
    )


def qmp(m: QemuMachine, command: str, **arguments: Any) -> dict[str, Any]:
    # Runs a QMP command and returns its reply; a QMP error reply raises QMPAPIError in the driver's reader, so a failed command never passes silently.
    assert m.qmp_client is not None, "QMP session is not open; start the machine first"
    return m.qmp_client.send(command, arguments)


def hotplug_nic(
    m: QemuMachine, netdev_id: str, vde_socket: str, mac: str, bus: str
) -> None:
    # Guarantees the guest has a new interface with the given MAC, or fails with the links and udev details of what appeared.
    before = m.succeed("ls /sys/class/net").split()
    qmp(m, "netdev_add", type="vde", id=netdev_id, sock=vde_socket)
    qmp(
        m,
        "device_add",
        driver="virtio-net-pci",
        netdev=netdev_id,
        mac=mac,
        id=netdev_id,
        bus=bus,
    )
    found = f"for f in /sys/class/net/*/address; do [ \"$(cat \"$f\")\" = {mac} ] && echo found; done"
    try:
        wait_output(m, found, lambda output: "found" in output)
    except AssertionError as error:
        links = m.execute("ip -o link")[1]
        appeared = [
            name for name in m.succeed("ls /sys/class/net").split() if name not in before
        ]
        udev = "".join(
            m.execute(f"udevadm info /sys/class/net/{name}")[1] for name in appeared
        )
        raise AssertionError(
            f"hot-plugged NIC {mac} never appeared: {error}\nip -o link:\n{links}\nudevadm info of new interfaces {appeared}:\n{udev}"
        ) from error


def set_link(m: QemuMachine, netdev_id: str, up: bool) -> None:
    # Sets the link state of a netdev through QMP and returns without waiting for carrier, which callers check.
    qmp(m, "set_link", name=netdev_id, up=up)


def assert_no_hot_restarts(m: QemuMachine) -> None:
    # Guarantees no unit hit its start limit and none restarted in a tight loop. Another unit may legitimately
    # ask for a unit that is waiting out its restart delay, so a few immediate restarts are allowed; a loop is hundreds.
    lines = m.succeed("journalctl -b --no-pager").splitlines()
    limited = [line for line in lines if "Failed with result 'start-limit-hit'" in line]
    immediate = [line for line in lines if "Scheduled restart job immediately on client request" in line]
    assert not limited, "\n".join(limited[:10])
    assert len(immediate) <= 20, f"{len(immediate)} immediate restarts, for example:\n" + "\n".join(immediate[:10])


def assert_no_keepalived_script_errors(m: QemuMachine) -> None:
    # Guarantees keepalived logged no line showing a check script it could not run this boot, since such a check counts as passed.
    lines = m.succeed("journalctl -b -u keepalived --no-pager").splitlines()
    errors = [
        line
        for line in lines
        if any(marker in line for marker in ("isabling", "Couldn't set", "Error exec-ing", "is not executable", "Unable to set"))
    ]
    assert not errors, "\n".join(errors[:10])


def write_proc(m: QemuMachine, path: str, value: str) -> None:
    # Guarantees the sysctl is written, with path in slash form so interface names containing dots work.
    m.succeed(f"echo {value} > /proc/sys/{path}")


def wait_output(
    m: QemuMachine,
    command: str,
    predicate: Callable[[str], bool],
    timeout: int = 60,
) -> str:
    # Guarantees the returned output of command satisfies predicate; on timeout raises with the last output.
    deadline = monotonic() + timeout
    while True:
        _, output = m.execute(command)
        if predicate(output):
            return output
        if monotonic() >= deadline:
            raise AssertionError(
                f"timed out after {timeout}s waiting on {command!r}; last output:\n{output}"
            )
