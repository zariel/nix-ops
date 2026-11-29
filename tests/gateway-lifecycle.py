import os
import re
import shlex


def invocation(unit):
    # InvocationID changes on each start, so equality across a step shows the unit was not restarted.
    return gateway.succeed(f"systemctl show {unit} -p InvocationID --value").strip()


def ids(units):
    # Maps each unit to its current InvocationID.
    return {unit: invocation(unit) for unit in units}


def active(unit):
    # Reports whether systemd considers the unit active, without failing the test.
    return gateway.execute(f"systemctl is-active {unit}")[0] == 0


def vip_count(iface, cidr):
    # Counts the copies of a VIP on an interface, so a duplicate left behind by a restart shows up as more than one.
    return int(gateway.succeed(f"ip -4 addr show dev {iface} | grep -c 'inet {cidr}'").strip())


isp.start()
lan.start()
gateway.start()
isp.wait_for_unit("multi-user.target")
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("systemctl is-active keepalived.service", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)

# Trusted client on lan, as in gateway-hardening.py.
lan.succeed("ip netns add trusted; ip link add peer link eth1 type vlan id 20; ip link set peer netns trusted; ip -n trusted link set lo up; ip -n trusted link set peer up; ip -n trusted addr add 10.1.2.10/24 dev peer; ip -n trusted route add default via 10.1.2.1")
gateway.fail("ip link show wan0")

stable = [
    "keepalived.service",
    "systemd-networkd.service",
    "frr.service",
    "kea-dhcp4-server.service",
    "chronyd.service",
    "bind.service",
    "matchbox.service",
    "atftpd.service",
    "prometheus-node-exporter.service",
    "discovery-reflector.service",
    "sshd.service",
]
before = ids(stable)
# The cursor is taken after the initial VRRP election, so later journal entries are only the transitions this test causes.
keepalived_cursor = gateway.succeed("journalctl -u keepalived -n 0 --show-cursor --no-pager").strip().split("cursor: ")[-1]

# T1: late WAN hot-plug. The NIC joins the VDE switch that carries the ISP's VLAN.
hotplug = [
    gateway.send_monitor_command("netdev_add vde,id=wanhp,sock=" + os.environ["QEMU_VDE_SOCKET_2"]),
    gateway.send_monitor_command("device_add virtio-net-pci,netdev=wanhp,mac=52:54:00:12:ff:01,id=wanhp-dev,bus=hotplug0"),
]
print("QEMU monitor replies:", [re.sub(r"\x1b\[[0-9;]*[A-Za-z]", "", reply)[-300:] for reply in hotplug])
assert not any("rror" in reply for reply in hotplug), hotplug
gateway.wait_until_succeeds("ip link show wan0", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.", timeout=120)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=120)
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'", timeout=60)
gateway.wait_until_succeeds("tc qdisc show dev wan0 | grep cake", timeout=120)
for unit in ("gateway-cake.service", "link-configured@wan0.service", "gateway-wan.service"):
    assert active(unit), unit
assert ids(stable) == before, (before, ids(stable))
gateway.succeed("systemctl --failed --no-legend | wc -l | grep -x 0")

# T2: rebind. The WAN NIC is a virtio device, so its unbind and bind files sit under its bus, not under pci.
device = gateway.succeed("basename $(readlink -f /sys/class/net/wan0/device)").strip()
driver = gateway.succeed("basename $(readlink -f /sys/class/net/wan0/device/driver)").strip()
bus = gateway.succeed("basename $(readlink -f /sys/class/net/wan0/device/subsystem)").strip()
gateway.succeed(f"echo {device} > /sys/bus/{bus}/drivers/{driver}/unbind")
gateway.wait_until_succeeds("! systemctl is-active gateway-cake.service", timeout=30)
gateway.wait_until_succeeds("! ip link show wan0", timeout=30)
gateway.fail("ip link show wan0")
gateway.succeed(f"echo {device} > /sys/bus/{bus}/drivers/{driver}/bind")
gateway.wait_until_succeeds("ip link show wan0", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.", timeout=120)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=120)
gateway.wait_until_succeeds("systemctl is-active gateway-cake.service", timeout=120)
assert ids(stable) == before, (before, ids(stable))

# T3: WAN outage. The link goes down for 30 s and comes back without restarting the units that bind to wan0.
wan_units = ("gateway-cake.service", "gateway-wan.service", "link-configured@wan0.service")
wan_before = ids(wan_units)
gateway.send_monitor_command("set_link wanhp off")
gateway.sleep(30)
gateway.send_monitor_command("set_link wanhp on")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=30)
assert ids(stable) == before, (before, ids(stable))
assert ids(wan_units) == wan_before, (wan_before, ids(wan_units))
# grep -c exits 1 when it counts zero, so its status is discarded and the count is checked instead.
state_lines = gateway.succeed(f"journalctl -u keepalived --after-cursor {shlex.quote(keepalived_cursor)} --no-pager | grep -c STATE || true").strip()
assert state_lines == "0", state_lines

# T13: crash loops. Each unit is SIGKILLed ten times and must come back, leaving both VIPs, the WAN and NAT intact.
for unit in (
    "keepalived.service",
    "frr.service",
    "kea-dhcp4-server.service",
    "systemd-networkd.service",
    "sshd.service",
):
    for _ in range(10):
        gateway.execute(f"systemctl kill -s KILL {unit}")
        gateway.sleep(1)
    # The restart backoff grows to 30 s, so a unit can take a while to settle.
    gateway.wait_until_succeeds(f"systemctl is-active {unit}", timeout=240)

gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
assert vip_count("bond0.20", "10.1.2.1/24") == 1, "10.1.2.1/24 is missing or duplicated on bond0.20"
assert vip_count("bond0.10", "10.1.1.1/24") == 1, "10.1.1.1/24 is missing or duplicated on bond0.10"
gateway.succeed("ip route show default | grep 'via 198.18.0.1 dev wan0'")
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'", timeout=60)
gateway.wait_until_succeeds("systemctl --failed --no-legend | wc -l | grep -x 0", timeout=60)

# T14: networkd restart. Restarting systemd-networkd must not remove wan0's addresses or routes, restart its consumers, or change forwarding.
consumers = [
    "keepalived.service",
    "frr.service",
    "kea-dhcp4-server.service",
    "chronyd.service",
    "bind.service",
    "matchbox.service",
    "atftpd.service",
    "prometheus-node-exporter.service",
    "discovery-reflector.service",
    "gateway-cake.service",
    "gateway-wan.service",
] + [f"link-configured@{i}.service" for i in ("lo", "bond0.10", "bond0.20", "bond0.30", "bond0.40", "bond0.60", "bond0.100", "bond0.3001", "wan0")]
consumer_ids = ids(consumers)

forwarding_expected = {
    "/proc/sys/net/ipv4/conf/all/forwarding": "1",
    "/proc/sys/net/ipv6/conf/all/forwarding": "1",
    "/proc/sys/net/ipv4/conf/bond0.20/forwarding": "1",
    # networkd sets IPv4Forwarding=no on vrf-oob and IPv6Forwarding=false on bond0.60.
    "/proc/sys/net/ipv4/conf/vrf-oob/forwarding": "0",
    "/proc/sys/net/ipv6/conf/bond0.60/forwarding": "0",
}
forwarding = {path: gateway.succeed(f"cat {path}").strip() for path in forwarding_expected}
assert forwarding == forwarding_expected, forwarding

gateway.succeed("(ip monitor address link route > /tmp/monitor.log 2>&1 &)")
for _ in range(3):
    gateway.succeed("systemctl restart systemd-networkd.service")
    gateway.wait_until_succeeds("systemctl is-active systemd-networkd.service")
    gateway.sleep(3)
gateway.succeed("pkill -f 'ip monitor'")

deleted = gateway.succeed("grep '^Deleted' /tmp/monitor.log || true")
for link in ("wan0", "bond0.10", "bond0.20"):
    assert link not in deleted, deleted
assert ids(consumers) == consumer_ids, (consumer_ids, ids(consumers))
forwarding_after = {path: gateway.succeed(f"cat {path}").strip() for path in forwarding_expected}
assert forwarding_after == forwarding, (forwarding, forwarding_after)
wan_flags = gateway.succeed("ip -o link show wan0").split("<")[1].split(">")[0].split(",")
assert "UP" in wan_flags, wan_flags
gateway.succeed("ip -4 addr show dev wan0 | grep -F 198.18.0.")
gateway.succeed("ip route show default | grep 'via 198.18.0.1 dev wan0'")
assert vip_count("bond0.20", "10.1.2.1/24") == 1, "10.1.2.1/24 is missing or duplicated on bond0.20"
assert vip_count("bond0.10", "10.1.1.1/24") == 1, "10.1.1.1/24 is missing or duplicated on bond0.10"
gateway.succeed("systemctl --failed --no-legend | wc -l | grep -x 0")
