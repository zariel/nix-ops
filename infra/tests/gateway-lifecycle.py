import os


def active(unit):
    # Reports whether systemd considers the unit active, without failing the test.
    return gateway.execute(f"systemctl is-active {unit}")[0] == 0


isp.start()
lan.start()
gateway.start()
isp.wait_for_unit("multi-user.target")
wait_gateway_ready(gateway)
assert_fixture_ready(gateway, lan)
wait_vips(gateway)

add_trusted_client(lan)
gateway.fail("ip link show wan0")
gateway.wait_for_unit("multi-user.target")
addresses = "gateway-addresses-ready.target"
dhcp = "gateway-dhcp-links-ready.target"
vrrp = "gateway-vrrp-links-ready.target"
for target in (addresses, dhcp, vrrp):
    assert active(target), target
gateway.succeed("ip -4 addr show lo | grep -F '10.5.0.8/32'")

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
core_routes = "ip -4 route show default proto bgp"
core_next_hop = "via 10.254.0.0 dev core"
wait_output(lan, core_routes, lambda output: core_next_hop in output, timeout=60)
set_link(gateway, "wanhp", False)
gateway.wait_until_succeeds("ip -o link show wan0 | grep -F NO-CARRIER", timeout=30)
gateway.sleep(30)
wait_output(lan, core_routes, lambda output: core_next_hop not in output, timeout=30)
set_link(gateway, "wanhp", True)
gateway.wait_until_succeeds("! ip -o link show wan0 | grep -F NO-CARRIER", timeout=60)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=30)
wait_output(lan, core_routes, lambda output: core_next_hop in output, timeout=60)
assert invocation_ids(gateway, stable) == before, (before, invocation_ids(gateway, stable))
assert invocation_ids(gateway, wan_units) == wan_before, (wan_before, invocation_ids(gateway, wan_units))
keepalived_during_outage = journal_since(gateway, "keepalived", keepalived_cursor)
assert "STATE" not in keepalived_during_outage, keepalived_during_outage

# T13: crash loops. Each unit is SIGKILLed twelve times, each after it is active again, and must come back, leaving both VIPs, the WAN and NAT intact.
# The RestartSec=0 override applies to the loop only; systemd-networkd keeps its restart delay, see below.
crash_units = (
    "keepalived.service",
    "frr.service",
    "kea-dhcp4-server.service",
    "sshd.service",
)
networkd = "systemd-networkd.service"
for unit in (*crash_units, networkd):
    interval = gateway.succeed(f"systemctl show {unit} -p StartLimitIntervalUSec --value").strip()
    assert interval == "0", f"{unit} has StartLimitIntervalUSec={interval}"

for unit in crash_units:
    restarts_before = int(gateway.succeed(f"systemctl show {unit} -p NRestarts --value").strip())
    try:
        override_unit(gateway, unit, "[Service]\nRestartSec=0\n", {"RestartUSec": "0"})
        for kills in range(12):
            gateway.wait_until_succeeds(f"systemctl is-active {unit}", timeout=30)
            gateway.execute(f"systemctl kill -s KILL {unit}")
            # The unit stays active until systemd reaps it, so the restart counter is what shows the kill took effect.
            gateway.wait_until_succeeds(f"test $(systemctl show {unit} -p NRestarts --value) -gt {restarts_before + kills}", timeout=30)
        gateway.wait_until_succeeds(f"systemctl is-active {unit}", timeout=120)
        restarts_after = int(gateway.succeed(f"systemctl show {unit} -p NRestarts --value").strip())
        assert restarts_after - restarts_before >= 12, (
            f"{unit} restarted {restarts_after - restarts_before} times, NRestarts {restarts_before} -> {restarts_after}, expected at least 12"
        )
        gateway.fail(f"systemctl is-failed {unit}")
    finally:
        gateway.execute(f"rm -rf /run/systemd/system.control/{unit}.d && systemctl daemon-reload")

# With RestartSec=0 networkd's restart blocks on systemd-networkd-persistent-storage.service, whose ExecStop needs networkd,
# so networkd is killed once with its production delay.
networkd_restarts_before = int(gateway.succeed(f"systemctl show {networkd} -p NRestarts --value").strip())
gateway.succeed(f"systemctl kill -s KILL {networkd}")
gateway.wait_until_succeeds(f"test $(systemctl show {networkd} -p NRestarts --value) -gt {networkd_restarts_before}", timeout=60)
gateway.wait_until_succeeds(f"systemctl is-active {networkd}", timeout=60)
networkd_restarts_after = int(gateway.succeed(f"systemctl show {networkd} -p NRestarts --value").strip())
assert networkd_restarts_after - networkd_restarts_before == 1, (
    f"{networkd} restarted {networkd_restarts_after - networkd_restarts_before} times after one SIGKILL, NRestarts {networkd_restarts_before} -> {networkd_restarts_after}"
)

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
] + [f"link-configured@{i}.service" for i in ("lo", "bond0.10", "bond0.20", "bond0.30", "br40", "bond0.60", "bond0.100", "bond0.3001", "wan0")]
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

# T16: VLAN device flap. discovery-reflector is bound to its VLAN devices, so losing one stops it, and networkd recreating the device must start it again as a new invocation.
# `networkctl reload` does not recreate a deleted stacked VLAN when no file changed, so the test uses `networkctl reconfigure bond0`, which reconfigures unconditionally.
reflector = "discovery-reflector.service"
flap_consumers = ["keepalived.service", "kea-dhcp4-server.service", "frr.service"]
reflector_before = invocation_ids(gateway, [reflector])[reflector]
flap_consumer_ids = invocation_ids(gateway, flap_consumers)

assert active(reflector), reflector
gateway.succeed("ip link delete bond0.60")
gateway.wait_until_succeeds(f"! systemctl is-active {reflector}", timeout=30)
# This VLAN serves DHCP but has no role in the VRRP election. Its loss
# invalidates only the DHCP milestone and leaves existing daemons running.
gateway.wait_until_succeeds(f"! systemctl is-active {dhcp}", timeout=30)
assert active(addresses) and active(vrrp)
assert invocation_ids(gateway, flap_consumers) == flap_consumer_ids

# A missing device can time out the start job before netflector runs. Its
# device-triggered start must recover even after that dependency failure.
missing_device = "sys-subsystem-net-devices-bond0.60.device"
override_unit(gateway, missing_device, "[Unit]\nJobTimeoutSec=3s\n", {"JobTimeoutUSec": "3s"})
try:
    gateway.fail(f"timeout --preserve-status 15 systemctl start {reflector}")
    gateway.succeed(f"journalctl -b -u {reflector} --no-pager | grep -F \"failed with result 'dependency'\"")
finally:
    gateway.succeed(f"rm -rf /run/systemd/system.control/{missing_device}.d; systemctl daemon-reload")

gateway.succeed("networkctl reconfigure bond0")
gateway.wait_until_succeeds("ip link show bond0.60", timeout=60)
gateway.wait_until_succeeds(f"systemctl is-active {reflector}", timeout=60)
gateway.wait_until_succeeds(f"systemctl is-active {dhcp}", timeout=60)
gateway.succeed("ip -4 addr show bond0.60 | grep -F '10.1.4.1/24'")
reflector_after = invocation_ids(gateway, [reflector])[reflector]
assert reflector_after != reflector_before, f"{reflector} kept InvocationID {reflector_before} across the bond0.60 flap"
assert invocation_ids(gateway, flap_consumers) == flap_consumer_ids, (flap_consumer_ids, invocation_ids(gateway, flap_consumers))

# T17: Removing ifb0 must leave WAN ingress unshaped and usable until networkd recreates it.
cake = "gateway-cake.service"
cake_before = invocation_ids(gateway, [cake])
gateway.succeed("tc filter show dev wan0 parent ffff: | grep -F mirred")
gateway.succeed("ip link delete ifb0")
gateway.wait_until_succeeds(f"! systemctl is-active {cake}", timeout=30)
gateway.wait_until_succeeds("! tc qdisc show dev wan0 | grep -F 'qdisc ingress'", timeout=30)
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'", timeout=60)

gateway.succeed("systemctl restart systemd-networkd")
gateway.wait_until_succeeds("ip link show ifb0", timeout=60)
gateway.wait_until_succeeds(f"systemctl is-active {cake}", timeout=60)
gateway.succeed("tc filter show dev wan0 parent ffff: | grep -F mirred")
assert invocation_ids(gateway, [cake]) != cake_before

# DHCP sockets follow the recreated guest VLAN without restarting Kea. Use
# the packet client so a listening socket with the old ifindex cannot pass.
add_vlan_client(lan, "guest", 30)
# The packet client uses a UDP socket, which needs an IPv4 address to receive
# the broadcast offer even though it leaves the offered address unconfigured.
lan.succeed("ip -n guest addr add 192.168.2.10/24 dev peer")
guest_dhcp = "ip netns exec guest python /etc/gateway-dhcp.py guest"
lan.succeed(guest_dhcp)
kea = "kea-dhcp4-server.service"
kea_before = invocation_ids(gateway, [kea])
old_ifindex = gateway.succeed("cat /sys/class/net/bond0.30/ifindex")
gateway.succeed("ip link delete bond0.30; networkctl reconfigure bond0")
gateway.wait_until_succeeds("systemctl is-active link-configured@bond0.30.service", timeout=60)
assert gateway.succeed("cat /sys/class/net/bond0.30/ifindex") != old_ifindex
lan.succeed(guest_dhcp)
assert invocation_ids(gateway, [kea]) == kea_before

# The crash-burst test deliberately sets RestartSec=0 for these units.
assert_no_hot_restarts(gateway, fast_restart_units=crash_units)
