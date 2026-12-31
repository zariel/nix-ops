import time


def assert_degraded():
    for unit in (
        "keepalived.service",
        "kea-dhcp4-server.service",
        "nftables.service",
        "systemd-networkd.service",
        "sshd.service",
    ):
        state = unit_state(gateway, unit)
        assert state == "active", f"{unit} is {state}"
    # A boot with no LAN carrier is still a good boot: the check waits for neither carrier nor WAN.
    gateway.wait_until_succeeds("systemctl is-active gateway-boot-ready.service", timeout=60)
    # keepalived holds no VIP and reports FAULT while its tracked transit link is down.
    gateway.fail("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")
    gateway.fail("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24")
    gateway.wait_until_succeeds("journalctl -b -u keepalived --no-pager | grep -F 'FAULT'", timeout=60)
    # Kea retries its sockets while the carrier is down; the retries running out is the failure, so it must not be logged.
    kea_gave_up = gateway.succeed(
        "journalctl -b -u kea-dhcp4-server --no-pager | grep -c DHCP4_FATAL_OPEN_SOCKETS_FAILED || true"
    ).strip()
    assert kea_gave_up == "0", f"kea-dhcp4 logged DHCP4_FATAL_OPEN_SOCKETS_FAILED {kea_gave_up} time(s)"
    # Administration is not checked over an out-of-band link: this test has none.
    # The instances report through execute, so a state other than active is shown verbatim.
    states = {
        interface: gateway.execute(f"systemctl is-active link-configured@{interface}.service")[1].strip()
        for interface in ("bond0.10", "bond0.20")
    }
    assert set(states.values()) == {"active"}, states
    gateway.succeed("systemctl --failed --no-legend | wc -l | grep -x 0")


start_all()
assert_fixture_ready(gateway, lan)

# The primary is MASTER on both VLANs, and the backup holds neither VIP.
gateway.wait_until_succeeds("systemctl is-active keepalived.service")
wait_vips(gateway)
# wan0 must come up although it was renamed before stage 2 started; without the
# rename in the initrd this would not exercise the production boot.
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=120)
renamed, switched = (
    float(gateway.succeed(f"journalctl -b -o short-monotonic --no-pager | grep -m1 -E '{event}' | tr -d '[]' | awk '{{print $1}}'"))
    for event in ("wan0: renamed from", "Switching root")
)
assert renamed < switched, f"wan0 was renamed at {renamed}, after the initrd ended at {switched}"
gateway.wait_until_succeeds("systemctl is-active link-configured@wan0.service", timeout=30)
# keepalived logs through syslog, so the line can trail the VIPs by a moment.
gateway.wait_until_succeeds("journalctl -b -u keepalived --no-pager | grep 'Entering MASTER STATE'", timeout=30)
backup.wait_for_unit("keepalived.service")
# The backup's VRRP waits out vrrp_startup_delay (10 s) before it can take over.
wait_vrrp_standby(backup)
add_trusted_client(lan)

# keepalived releases the VIPs and sends a priority-0 advert as shutdown starts, so the backup takes over without waiting out the advert timeout.
# The unit is read while the gateway still runs; keepalived stops before nftables, so the VIPs are released before the guard goes in.
keepalived_after = gateway.succeed("systemctl show -p After --value keepalived.service")
start = time.monotonic()
poweroff_nowait(gateway)
deadline = start + 10
while True:
    status, _ = backup.execute("ip -4 addr show dev trusted | grep -F 10.1.2.1/24")
    if status == 0 or time.monotonic() >= deadline:
        break
elapsed = time.monotonic() - start
assert status == 0 and elapsed < 2.0, f"backup took {elapsed:.3f} s to hold 10.1.2.1 (status {status})"
assert backup_vips(backup), "backup does not hold both gateway VIPs after the takeover"
assert "nftables.service" in keepalived_after.split(), keepalived_after
gateway.wait_for_shutdown()
lan.wait_until_succeeds("ip netns exec trusted ping -c1 -W2 10.1.2.1", timeout=15)

# The link is taken down through the QEMU monitor right after start, long before the guest driver raises it.
gateway.start()
set_link(gateway, "vlan1", False)
gateway.wait_until_succeeds("ip -o link show bond0 | grep -F NO-CARRIER", timeout=60)

# With no LAN carrier, sshd and keepalived still start.
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("systemctl is-active keepalived.service", timeout=120)

# The gateway stays degraded across the window, and a switch completes inside it.
assert_degraded()
kea = "kea-dhcp4-server.service"
kea_before = invocation_ids(gateway, [kea])
gateway.sleep(60)
# At least two attempts on the same interface prove that the server retries
# the socket open while the carrier is down.
attempts = gateway.succeed(
    "journalctl -b -u kea-dhcp4-server --no-pager | grep -c 'DHCPSRV_OPEN_SOCKET_FAIL.*bond0.20 is not running'"
).strip()
assert int(attempts) >= 2, attempts
# A switch must not block on a link that waits for carrier.
gateway.succeed("timeout 60 /run/current-system/bin/switch-to-configuration test")
gateway.sleep(90)
assert_degraded()

# Carrier returns: with no preemption delay the primary reclaims both VIPs at once, and the backup releases them.
set_link(gateway, "vlan1", True)
gateway.wait_until_succeeds("! ip -o link show bond0 | grep -F NO-CARRIER", timeout=60)
assert_fixture_ready(gateway, lan)
wait_vips(gateway, timeout=90)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)

# BGP to the core is re-established over the restored transit link.
gateway.wait_until_succeeds("vtysh -c 'show bgp neighbors 10.254.0.1' | grep -F 'BGP state = Established'", timeout=120)

# A Trusted client is issued a DHCP lease by the restored gateway.
lan.succeed("ip netns exec trusted python /etc/gateway-dhcp.py trusted")
assert invocation_ids(gateway, [kea]) == kea_before
assert_no_hot_restarts(gateway)
