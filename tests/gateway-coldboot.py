import time


def assert_degraded():
    # One unit per command: systemctl is-active with several names succeeds when any one is active.
    for unit in (
        "keepalived.service",
        "kea-dhcp4-server.service",
        "nftables.service",
        "systemd-networkd.service",
        "sshd.service",
    ):
        gateway.succeed(f"systemctl is-active {unit}")
    # A boot with no LAN carrier is still a good boot: the check waits for neither carrier nor WAN.
    gateway.succeed("systemctl is-active gateway-boot-ready.service")
    # keepalived holds no VIP and reports FAULT while its tracked transit link is down.
    gateway.fail("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")
    gateway.fail("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24")
    gateway.wait_until_succeeds("journalctl -u keepalived --no-pager | grep -F 'FAULT'")
    # Administration is not checked over an out-of-band link: this test has none.
    # The instances report through execute, so a state other than active is shown verbatim.
    states = {
        interface: gateway.execute(f"systemctl is-active link-configured@{interface}.service")[1].strip()
        for interface in ("bond0.10", "bond0.20")
    }
    assert set(states.values()) == {"active"}, states
    gateway.succeed("systemctl --failed --no-legend | wc -l | grep -x 0")


start_all()

# The primary is MASTER on both VLANs, and the backup holds neither VIP.
gateway.wait_until_succeeds("systemctl is-active keepalived.service")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")
gateway.succeed("journalctl -u keepalived | grep 'Entering MASTER STATE'")
backup.wait_for_unit("keepalived.service")
# The backup's VRRP waits out vrrp_startup_delay (10 s) before it can take over.
backup.sleep(12)
backup.fail("ip -4 addr show dev trusted | grep -F 10.1.2.1/24")

# keepalived releases the VIPs and sends a priority-0 advert as shutdown starts, so the backup takes over without waiting out the advert timeout.
start = time.monotonic()
# The shell dies with the VM, so its exit status is never read.
assert gateway.shell is not None
gateway.shell.send(b"systemctl poweroff --no-block\n")
deadline = start + 10
while True:
    status, _ = backup.execute("ip -4 addr show dev trusted | grep -F 10.1.2.1/24")
    if status == 0 or time.monotonic() >= deadline:
        break
elapsed = time.monotonic() - start
assert status == 0 and elapsed < 2.0, f"backup took {elapsed:.3f} s to hold 10.1.2.1 (status {status})"
backup.succeed("ip -4 addr show dev servers | grep -F 10.1.1.1/24")
gateway.wait_for_shutdown()

# The link is taken down through the QEMU monitor right after start, long before the guest driver raises it.
gateway.start()
gateway.send_monitor_command("set_link vlan1 off")

# With no LAN carrier, sshd and keepalived still start.
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("systemctl is-active keepalived.service", timeout=120)

# The gateway stays degraded across the window, and a switch completes inside it.
assert_degraded()
gateway.sleep(60)
# A switch must not block on a link that waits for carrier.
gateway.succeed("timeout 60 /run/current-system/bin/switch-to-configuration test")
gateway.sleep(90)
assert_degraded()

# Carrier returns: the primary reclaims both VIPs after the shortened preempt delay, and the backup releases them.
gateway.send_monitor_command("set_link vlan1 on")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=90)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=90)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)

# BGP to the core is re-established over the restored transit link.
gateway.wait_until_succeeds("vtysh -c 'show bgp neighbors 10.254.0.1' | grep -F 'BGP state = Established'", timeout=120)

# A Trusted client is issued a DHCP lease by the restored gateway.
lan.succeed("ip netns add trusted; ip link add peer link eth1 type vlan id 20; ip link set peer netns trusted; ip -n trusted link set lo up; ip -n trusted link set peer up; ip -n trusted addr add 10.1.2.10/24 dev peer")
lan.succeed("ip netns exec trusted python /etc/gateway-dhcp.py trusted")
