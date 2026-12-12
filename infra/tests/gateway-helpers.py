import re
from shlex import quote
from time import monotonic
from typing import Any, Callable, Collection

from test_driver.machine import QemuMachine

# The gateway's VIPs and the devices that carry them on the gateway and on the backup.
GATEWAY_VIPS = (("bond0.20", "10.1.2.1/24"), ("bond0.10", "10.1.1.1/24"))
BACKUP_VIPS = (("trusted", "10.1.2.1/24"), ("servers", "10.1.1.1/24"))

# -n stops ssh from reading the driver's next command from stdin.
ssh_options = "-n -F /dev/null -i /etc/test-ssh-key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=5"


def add_vlan_client(lan: QemuMachine, name: str, vlan: int) -> None:
    namespace = quote(name)
    lan.succeed(
        f"ip netns add {namespace} && ip link add peer link fabric type vlan id {vlan} && "
        f"ip link set peer netns {namespace} && ip -n {namespace} link set lo up && ip -n {namespace} link set peer up"
    )


def add_trusted_client(lan: QemuMachine) -> None:
    add_vlan_client(lan, "trusted", 20)
    lan.succeed("ip -n trusted addr add 10.1.2.10/24 dev peer && ip -n trusted route add default via 10.1.2.1")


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


def assert_fixture_ready(gateway: QemuMachine, lan: QemuMachine, timeout: int = 60) -> None:
    # Guarantees the gateway:lan0 to lan:eth1 LACP bond is as production's: both ports at 10G full duplex and named
    # by their 10-* link files, a LACP partner, both ports collecting and distributing, and frames crossing the bond.
    # On failure it raises with the bonding, link and udev state of both nodes, which a test cannot otherwise show.
    def probe(device: str) -> str:
        return (
            f"echo speed $(cat /sys/class/net/{device}/speed 2>/dev/null); "
            f"echo duplex $(cat /sys/class/net/{device}/duplex 2>/dev/null); "
            f"udevadm info -q property /sys/class/net/{device}; "
            f"ip -d link show dev {device}; "
            "cat /proc/net/bonding/bond0"
        )

    def ready(output: str, link_file: str) -> bool:
        # The sync, collecting and distributing bits of the LACP port state; a port carries traffic only with all three.
        carrying = 0x08 | 0x10 | 0x20
        states = [int(value) for value in re.findall(r"ad_(?:actor|partner)_oper_port_state (\d+)", output)]
        lines = output.splitlines()
        return (
            "speed 10000" in lines
            and "duplex full" in lines
            and f"ID_NET_LINK_FILE={link_file}" in output
            and re.search(r"^\s*Partner Mac Address: (?!00:00:00:00:00:00$)", output, re.MULTILINE) is not None
            and len(states) == 2
            and all(value & carrying == carrying for value in states)
        )

    # The gateway's port is named by its production link file; the partner's is nixpkgs' wake-on-LAN link, which carries no speed, so the speed comes from the QEMU NIC.
    nodes = ((gateway, "lan0", "/etc/systemd/network/10-lan0.link"), (lan, "eth1", "/etc/systemd/network/40-eth1.link"))
    rejections = "journalctl -b -u systemd-udevd -u systemd-networkd --no-pager | grep -E 'Unknown key|Unknown section|ignoring file'"
    try:
        for machine, device, link_file in nodes:
            wait_output(machine, probe(device), lambda output, link_file=link_file: ready(output, link_file), timeout)
        lan.wait_until_succeeds("ping -c1 -W2 -I core 10.254.0.0", timeout=timeout)
        for machine, _, _ in nodes:
            rejected = machine.execute(rejections)[1]
            assert not rejected, f"systemd rejected a unit file this boot:\n{rejected}"
    except Exception as error:
        report = "".join(
            f"--- {device} ---\n{machine.execute(probe(device))[1]}"
            f"--- rejections ---\n{machine.execute(rejections)[1]}"
            f"--- kernel bond0 ---\n{machine.execute('journalctl -k | grep bond0 | tail')[1]}"
            for machine, device, _ in nodes
        )
        raise AssertionError(f"LACP fixture not ready: {error}\n{report}") from error


def override_unit(m: QemuMachine, unit: str, body: str, expect: dict[str, str]) -> None:
    # Guarantees a runtime drop-in with body is loaded for unit and each property in expect shows its value, so a
    # test that depends on the override fails here if systemd did not apply it.
    path = f"/run/systemd/system.control/{unit}.d/zz-override.conf"
    # printf expands the escaped newlines, which keeps the command on one line for the driver's shell.
    escaped = quote(body.replace("\n", "\\n"))
    m.succeed(f"mkdir -p /run/systemd/system.control/{unit}.d && printf %b {escaped} > {path} && systemctl daemon-reload")
    drop_in_paths = m.succeed(f"systemctl show -p DropInPaths --value {unit}")
    actual = {prop: m.succeed(f"systemctl show -p {prop} --value {unit}").strip() for prop in expect}
    if path not in drop_in_paths or actual != expect:
        cat = m.execute(f"systemctl cat {unit}")[1]
        raise AssertionError(
            f"{unit} did not take {path}: DropInPaths={drop_in_paths.strip()!r}, properties={actual}, expected {expect}\n{cat}"
        )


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


def trusted_probe_via_gateway_node(lan: QemuMachine, port: int = 443, target: str = "198.18.0.1") -> bool:
    # Reports whether Trusted reaches target:port with its default route on the gateway node, not the VIP, so the
    # probe cannot pass through the backup. The route goes back to the VIP even when the probe raises.
    lan.succeed("ip -n trusted route replace default via 10.1.2.5")
    try:
        status, _ = lan.execute(f"ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/{target}/{port}'")
    finally:
        lan.succeed("ip -n trusted route replace default via 10.1.2.1")
    return status == 0


def assert_no_hot_restarts(m: QemuMachine, fast_restart_units: Collection[str] = ()) -> None:
    # Check the manager's journal across the boot, including restart counters
    # that an explicit stop or start may have reset.
    lines = m.succeed("journalctl -b _PID=1 -o short-monotonic --no-pager").splitlines()
    limited = [line for line in lines if "Failed with result 'start-limit-hit'" in line]
    immediate = [line for line in lines if "Scheduled restart job immediately on client request" in line]
    previous = {}
    hot = []
    for line in lines:
        match = re.search(
            r"^\[\s*(\d+\.\d+)\].*systemd\[1\]: (\S+): Scheduled restart job, restart counter is at (\d+)",
            line,
        )
        if not match:
            continue
        timestamp, unit, counter = match.groups()
        when, attempt = float(timestamp), int(counter)
        if unit in previous and unit not in fast_restart_units:
            before, prior_attempt = previous[unit]
            # Production retries have at least one second of backoff. Leave
            # half a second of margin for how the manager timestamps the jobs.
            if attempt == prior_attempt + 1 and when - before < 0.5:
                hot.append(line)
        previous[unit] = when, attempt

    assert not limited, "\n".join(limited[:10])
    assert not immediate, "\n".join(immediate[:10])
    assert not hot, "\n".join(hot[:10])


def assert_no_keepalived_script_errors(m: QemuMachine) -> None:
    # Guarantees keepalived logged no line showing a check script it could not run this boot, since such a check counts as passed. The patterns are the gateway's own list, read from the machine.
    patterns = [line for line in m.succeed("cat /etc/keepalived/script-error-patterns").splitlines() if line]
    lines = m.succeed("journalctl -b -u keepalived --no-pager").splitlines()
    errors = [line for line in lines if any(pattern in line for pattern in patterns)]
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
