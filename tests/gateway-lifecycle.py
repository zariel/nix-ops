import os
import re


def active(unit):
    # Reports whether systemd considers the unit active, without failing the test.
    return gateway.execute(f"systemctl is-active {unit}")[0] == 0


isp.start()
lan.start()
gateway.start()
isp.wait_for_unit("multi-user.target")
wait_gateway_ready(gateway)
wait_vips(gateway)

add_trusted_client(lan)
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
before = invocation_ids(gateway, stable)
# The cursor is taken after the initial VRRP election, so later journal entries are only the transitions this test causes.
keepalived_cursor = journal_cursor(gateway, "keepalived")

# T1: late WAN hot-plug. The NIC joins the VDE switch that carries the ISP's VLAN.
hotplug_nic(gateway, "wanhp", os.environ["QEMU_VDE_SOCKET_2"], "52:54:00:12:ff:01", "hotplug0")
gateway.wait_until_succeeds("ip link show wan0", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.", timeout=120)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=120)
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'", timeout=60)
gateway.wait_until_succeeds("tc qdisc show dev wan0 | grep cake", timeout=120)
for unit in ("gateway-cake.service", "link-configured@wan0.service", "gateway-wan.service"):
    assert active(unit), unit
assert invocation_ids(gateway, stable) == before, (before, invocation_ids(gateway, stable))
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
assert invocation_ids(gateway, stable) == before, (before, invocation_ids(gateway, stable))

# T3: WAN outage. The link goes down for 30 s and comes back without restarting the units that bind to wan0.
wan_units = ["gateway-cake.service", "gateway-wan.service", "link-configured@wan0.service"]
wan_before = invocation_ids(gateway, wan_units)
set_link(gateway, "wanhp", False)
gateway.wait_until_succeeds("ip -o link show wan0 | grep -F NO-CARRIER", timeout=30)
gateway.sleep(30)
set_link(gateway, "wanhp", True)
gateway.wait_until_succeeds("! ip -o link show wan0 | grep -F NO-CARRIER", timeout=60)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=30)
assert invocation_ids(gateway, stable) == before, (before, invocation_ids(gateway, stable))
assert invocation_ids(gateway, wan_units) == wan_before, (wan_before, invocation_ids(gateway, wan_units))
keepalived_during_outage = journal_since(gateway, "keepalived", keepalived_cursor)
assert "STATE" not in keepalived_during_outage, keepalived_during_outage

# T13: crash loops. Each unit is SIGKILLed ten times and must come back, leaving both VIPs, the WAN and NAT intact.
# A start limit would stop systemd restarting a unit, so each unit must have none for the restarts to count as recovery.
crash_units = (
    "keepalived.service",
    "frr.service",
    "kea-dhcp4-server.service",
    "systemd-networkd.service",
    "sshd.service",
)
for unit in crash_units:
    interval = gateway.succeed(f"systemctl show {unit} -p StartLimitIntervalUSec --value").strip()
    assert interval == "0", f"{unit} has StartLimitIntervalUSec={interval}"

for unit in crash_units:
    restarts_before = int(gateway.succeed(f"systemctl show {unit} -p NRestarts --value").strip())
    for _ in range(10):
        gateway.execute(f"systemctl kill -s KILL {unit}")
        gateway.sleep(1)
    # The restart backoff grows to 30 s, so a unit can take a while to settle.
    gateway.wait_until_succeeds(f"systemctl is-active {unit}", timeout=240)
    restarts_after = int(gateway.succeed(f"systemctl show {unit} -p NRestarts --value").strip())
    # Most kills land while the unit waits out its restart delay, so only that it restarted is asserted.
    assert restarts_after - restarts_before >= 1, (unit, restarts_before, restarts_after)

gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
assert vip_count(gateway, "bond0.20", "10.1.2.1/24") == 1, "10.1.2.1/24 is missing or duplicated on bond0.20"
assert vip_count(gateway, "bond0.10", "10.1.1.1/24") == 1, "10.1.1.1/24 is missing or duplicated on bond0.10"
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
consumer_ids = invocation_ids(gateway, consumers)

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

# The monitor log must hold events, or an ip monitor that never ran would pass the deletion check.
gateway.succeed("test -s /tmp/monitor.log")
deleted = gateway.succeed("grep '^Deleted' /tmp/monitor.log || true")
deleted_links = [line for line in deleted.splitlines() if re.search(r"\bwan0\b|\bbond0\.10\b|\bbond0\.20\b", line)]
assert not deleted_links, deleted
assert invocation_ids(gateway, consumers) == consumer_ids, (consumer_ids, invocation_ids(gateway, consumers))
forwarding_after = {path: gateway.succeed(f"cat {path}").strip() for path in forwarding_expected}
assert forwarding_after == forwarding, (forwarding, forwarding_after)
wan_flags = gateway.succeed("ip -o link show wan0").split("<")[1].split(">")[0].split(",")
assert "UP" in wan_flags, wan_flags
gateway.succeed("ip -4 addr show dev wan0 | grep -F 198.18.0.")
gateway.succeed("ip route show default | grep 'via 198.18.0.1 dev wan0'")
assert vip_count(gateway, "bond0.20", "10.1.2.1/24") == 1, "10.1.2.1/24 is missing or duplicated on bond0.20"
assert vip_count(gateway, "bond0.10", "10.1.1.1/24") == 1, "10.1.1.1/24 is missing or duplicated on bond0.10"
gateway.succeed("systemctl --failed --no-legend | wc -l | grep -x 0")

assert_no_hot_restarts(gateway)
