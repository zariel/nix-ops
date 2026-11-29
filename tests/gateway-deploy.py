import shlex
import time

start_all()
wait_gateway_ready(gateway)
assert_fixture_ready(gateway, lan)
wait_vips(gateway)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")

# The backup stands by without either VIP, so each switch below starts with the gateway as the only owner.
backup.wait_for_unit("keepalived.service")
wait_vrrp_standby(backup)

add_trusted_client(lan)
trusted = f"ip netns exec trusted timeout 30 ssh {ssh_options} chris@10.1.2.5 "


# Polls without sleeping, so the bound is the clock rather than a poll interval.
def within(seconds, predicate, start):
    while not predicate():
        elapsed = time.monotonic() - start
        if elapsed >= seconds:
            raise AssertionError(f"condition not met within {seconds} s; {elapsed:.3f} s elapsed")


def wait_backup_released(timeout):
    # Guarantees the backup holds neither gateway VIP, so the gateway is the only owner of both.
    backup.wait_until_succeeds(
        "! ip -4 addr show dev trusted | grep -F 10.1.2.1/24 && ! ip -4 addr show dev servers | grep -F 10.1.1.1/24",
        timeout=timeout,
    )


def observe():
    # keepalived's MainPID is left out: a restart changes it, and the InvocationID checks cover keepalived.
    return {
        "wan": gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}'").strip(),
        "default": gateway.succeed("ip route show default").strip(),
    }


def unchanged(before):
    after = observe()
    assert after == before, (before, after)
    gateway.succeed("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")
    gateway.succeed("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24")
    gateway.succeed("sysctl -n net.ipv4.ip_forward | grep -x 1")
    gateway.succeed("ip link show wan0 | grep 'state UP'")


def deploy(configuration):
    # deploy-rs activates over SSH as the deploy user with sudo.
    lan.succeed(trusted + shlex.quote(f"sudo -n {configuration}/bin/switch-to-configuration test"))


def main_pid(unit):
    return gateway.succeed(f"systemctl show {unit} -p MainPID --value").strip()


def address_deletions(log, links):
    # Address deletions on the given links. The probe address and VIP that the next generation adds
    # are deleted on rollback by design, so they are not counted.
    probe = ("10.1.2.254", "10.1.3.200", "probe0", "192.0.2.1")
    return [
        line
        for line in log.splitlines()
        if line.startswith("Deleted")
        and " inet" in line
        and any(re.search(rf"\b{re.escape(link)}\b", line) for link in links)
        and not any(name in line for name in probe)
    ]


administrable(lan)
before = observe()
# VRRP state changes after this point would mean a deploy moved the VIPs.
cursor = journal_cursor(gateway, "keepalived")
# An administrator's session that is open during the deploy must survive it.
lan.succeed(f"ip netns exec trusted ssh {ssh_options} chris@10.1.2.5 'while sleep 1; do echo alive; done' >/tmp/held.log 2>&1 &")
lan.wait_until_succeeds("grep -q alive /tmp/held.log")

# T9: a routine deploy changes many things and disturbs nothing else. Units keep their InvocationIDs,
# no link goes down or loses an address, and a ping through NAT loses at most one packet.
links = ("wan0", "bond0.10", "bond0.20", "bond0.30", "bond0.40", "bond0.60", "bond0.100", "bond0.3001")
units = [
    "keepalived.service",
    "frr.service",
    "chronyd.service",
    "bind.service",
    "matchbox.service",
    "atftpd.service",
    "prometheus-node-exporter.service",
    "discovery-reflector.service",
    "gateway-cake.service",
    "gateway-wan.service",
    "gateway-guard.service",
    "gateway-boot-ready.service",
    "kea-dhcp4-server.service",
] + [f"link-configured@{link}.service" for link in ("lo",) + links]
ids_before = invocation_ids(gateway, units)
gateway.succeed("(ip monitor address link route > /tmp/deploy-monitor.log 2>&1 &)")
lan.succeed("ip netns exec trusted ping -i 0.2 -c 300 198.18.0.1 > /tmp/ping.log 2>&1 &")

next_cursor = journal_cursor(gateway, "keepalived")
deploy("/run/booted-system/specialisation/next")
gateway.succeed("nft list table inet deploy_probe; ip -4 addr show dev probe0 | grep -F 192.0.2.1")
unchanged(before)
administrable(lan)

# The units reload or are left alone, so none of them restarts. gateway-vrrp-reclaim is not in this list:
# it re-runs after any switch that changes keepalived, and this switch changes keepalived's configuration.
ids_after = invocation_ids(gateway, units)
assert ids_after == ids_before, (ids_before, ids_after)

# keepalived reloads its configuration once, and the reload changes no VRRP state.
wait_output(
    gateway,
    f"journalctl -u keepalived --after-cursor {shlex.quote(next_cursor)} --no-pager | grep -c 'Reload complete'",
    lambda output: output.strip() == "1",
    timeout=30,
)
assert "STATE" not in journal_since(gateway, "keepalived.service", next_cursor)

# The next generation's extra addresses and FRR network statement are applied.
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.254", timeout=30)
gateway.succeed("ip -4 addr show dev bond0.40 | grep -F 10.1.3.200")
lan.wait_until_succeeds("vtysh -c 'show ip route 192.0.2.1/32' | grep -F 10.254.0.0", timeout=60)

# Magic rollback reactivates the previous generation the same way, and removes what the next generation added.
back_cursor = journal_cursor(gateway, "keepalived")
deploy("/run/booted-system")
gateway.fail("nft list table inet deploy_probe")
gateway.wait_until_succeeds("! ip -4 addr show dev bond0.20 | grep -F 10.1.2.254", timeout=30)
lan.wait_until_succeeds("! vtysh -c 'show ip route 192.0.2.1/32' | grep -F 10.254.0.0", timeout=60)
unchanged(before)
administrable(lan)
assert invocation_ids(gateway, units) == ids_before, (ids_before, invocation_ids(gateway, units))
assert "STATE" not in journal_since(gateway, "keepalived.service", back_cursor)

# The ping runs for about 60 s from before the first switch, so wait for it to exit before reading it.
lan.wait_until_succeeds("! pgrep ping", timeout=120)
gateway.succeed("pkill -f 'ip monitor'")
monitor = gateway.succeed("cat /tmp/deploy-monitor.log")
deleted = address_deletions(monitor, links)
assert not deleted, deleted
down = [line for line in monitor.splitlines() if "state DOWN" in line and any(re.search(rf"\b{re.escape(link)}\b", line) for link in links)]
assert not down, down
ping = lan.succeed("cat /tmp/ping.log")
summary = re.search(r"(\d+) packets transmitted, (\d+) received", ping)
assert summary, ping
sent, received = map(int, summary.groups())
assert sent == 300, ping
assert sent - received <= 1, ping

# T10: a package bump gives the daemons and link services new store paths with identical contents, and
# gives systemd-networkd and link-configured@ an environment variable. keepalived's unit changes, so it
# restarts and gateway-vrrp-reclaim re-runs. FRR reloads in place, the link services are not restarted,
# and systemd-networkd restarts only because its unit changed.
keepalived_pid = main_pid("keepalived.service")
# frr.service's main process is watchfrr, which "frrinit.sh reload" replaces by design, so the
# routing daemons it supervises are what must keep running.
frr_daemons = {daemon: gateway.succeed(f"pidof {daemon}").strip() for daemon in ("zebra", "bgpd")}
ids_bump_before = invocation_ids(gateway, units + ["systemd-networkd.service"])
reclaim = "gateway-vrrp-reclaim.service"
reclaim_before = invocation_ids(gateway, [reclaim])[reclaim]
bump_cursor = journal_cursor(gateway, "keepalived")
gateway.succeed("(ip monitor address link route > /tmp/deploy-monitor-bumped.log 2>&1 &)")
# Started before the switch so that the ping covers the keepalived restart.
lan.succeed("ip netns exec trusted ping -i 0.2 -c 300 198.18.0.1 > /tmp/bump-ping.log 2>&1 &")

status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bumped/bin/switch-to-configuration test 2>&1"))
assert status == 0, output
gateway.succeed("pkill -f 'ip monitor'")

# The restarted keepalived takes both VIPs back within 15 s, and the reclaim unit has run again for it.
wait_vips(gateway, timeout=15)
assert unit_state(gateway, reclaim) == "active", unit_state(gateway, reclaim)
reclaim_after = invocation_ids(gateway, [reclaim])[reclaim]
assert reclaim_after != reclaim_before, (reclaim_before, reclaim_after)
unchanged(before)
administrable(lan)

# The restart changes keepalived's MainPID and InvocationID. During the switch the backup may take the
# VIPs; that is the expected short interruption, so no STATE line is asserted for this switch. Once the
# gateway holds them, the backup must have released them, so the gateway is the only owner again.
ids_bumped = invocation_ids(gateway, units + ["systemd-networkd.service"])
assert main_pid("keepalived.service") != keepalived_pid, "keepalived was not restarted by the bump"
assert ids_bumped["keepalived.service"] != ids_bump_before["keepalived.service"], ids_bumped
wait_backup_released(30)
assert {daemon: gateway.succeed(f"pidof {daemon}").strip() for daemon in frr_daemons} == frr_daemons, "frr daemons were restarted by the bump"
assert ids_bumped["systemd-networkd.service"] != ids_bump_before["systemd-networkd.service"], ids_bumped

# chronyd and Kea are reported rather than asserted, since their package change may restart them.
for unit in units:
    if unit == "keepalived.service":
        continue
    if unit in ("chronyd.service", "kea-dhcp4-server.service"):
        print(f"{unit}: {ids_bump_before[unit]} -> {ids_bumped[unit]}")
        continue
    assert ids_bumped[unit] == ids_bump_before[unit], (unit, ids_bump_before[unit], ids_bumped[unit])

# The switch leaves the link services running and says so.
assert re.search(r"NOT restarting the following changed units:[^\n]*link-configured@", output), output
bumped_monitor = gateway.succeed("cat /tmp/deploy-monitor-bumped.log")
assert not address_deletions(bumped_monitor, ["wan0"]), bumped_monitor

# The ping runs for about 60 s from before the bump switch, so wait for it to exit before reading it.
lan.wait_until_succeeds("! pgrep ping", timeout=120)
bump_ping = lan.succeed("cat /tmp/bump-ping.log")
bump_summary = re.search(r"(\d+) packets transmitted, (\d+) received", bump_ping)
assert bump_summary, bump_ping
bump_sent, bump_received = map(int, bump_summary.groups())
lost_seconds = (bump_sent - bump_received) * 0.2
print(f"Trusted WAN loss across the keepalived restart: {lost_seconds:.1f} s")
assert lost_seconds <= 10, bump_ping

deploy("/run/booted-system")
unchanged(before)
administrable(lan)

# A gateway whose priority is below the backup's cannot take its VIPs back, so the reclaim unit must fail the
# switch. Stopping keepalived hands both VIPs to the backup first.
gateway.succeed("systemctl stop keepalived.service")
within(15, lambda: backup_vips(backup), time.monotonic())

# The switch starts keepalived again through gateway-vrrp-reclaim's wants, with priority 50 below the backup's 100.
# The reclaim unit waits up to a minute before it fails the switch, so the SSH wrapper must outlast it:
# a killed client would leave the switch running on the gateway and holding its lock.
slow_trusted = trusted.replace("timeout 30", "timeout 180")
status, output = lan.execute(slow_trusted + shlex.quote("sudo -n /run/booted-system/specialisation/weak-gateway/bin/switch-to-configuration test 2>&1"))
assert status != 0 and "gateway-vrrp-reclaim" in output, output
assert backup_vips(backup), "the backup gave up its VIPs to a gateway that cannot hold them"
assert not any(vip_count(gateway, device, cidr) for device, cidr in GATEWAY_VIPS), "the weak gateway holds a VIP"

# Switching back to priority 200 must succeed, and the gateway takes both VIPs back from the backup.
lan.succeed(slow_trusted + shlex.quote("sudo -n /run/booted-system/bin/switch-to-configuration test"))
wait_vips(gateway, timeout=30)
wait_backup_released(30)
unchanged(before)
administrable(lan)

# The pre-switch check refuses the switch before activation, which replaces a failure during activation.
watched = ["keepalived.service", "frr.service", "systemd-networkd.service", "kea-dhcp4-server.service", "nftables.service", "gateway-guard.service", "link-configured@wan0.service"]
ids = invocation_ids(gateway, watched)
# Counters tick with background traffic, so compare the table without their values.
normalise = "sed -E 's/packets [0-9]+ bytes [0-9]+/packets N bytes N/'"
policy = gateway.succeed(f"nft list table inet gateway | {normalise}")
refused_cursor = journal_cursor(gateway, "keepalived")
status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bad-firewall/bin/switch-to-configuration test 2>&1"))
assert status != 0 and "Pre-switch check 'gateway-ruleset' failed" in output, output
gateway.succeed("nft list counter inet gateway policy_loaded")
assert gateway.succeed(f"nft list table inet gateway | {normalise}") == policy
assert invocation_ids(gateway, watched) == ids
assert "STATE" not in journal_since(gateway, "keepalived.service", refused_cursor)
unchanged(before)
administrable(lan)

# The Kea file is valid JSON, but kea-dhcp4 -t refuses its reservation, so the pre-switch check stops the switch first.
refused_units = ["keepalived.service", "frr.service", "systemd-networkd.service", "kea-dhcp4-server.service", "nftables.service", "gateway-guard.service"]
ids = invocation_ids(gateway, refused_units)
vips = gateway_vips(gateway)
status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bad-kea/bin/switch-to-configuration test 2>&1"))
assert status != 0 and "Pre-switch check 'gateway-kea' failed" in output, output
after = invocation_ids(gateway, refused_units)
assert after == ids, (ids, after)
assert gateway_vips(gateway) == vips, "the refused switch changed the VIPs"
unchanged(before)
administrable(lan)
# Kea is still running the configuration it had before the refused switch.
gateway.succeed("systemctl is-active kea-dhcp4-server.service")

# The keepalived file has an unbalanced brace, which keepalived --config-test refuses, so the pre-switch check stops the switch first.
ids = invocation_ids(gateway, refused_units)
vips = gateway_vips(gateway)
status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bad-keepalived/bin/switch-to-configuration test 2>&1"))
assert status != 0 and "Pre-switch check 'gateway-keepalived' failed" in output, output
after = invocation_ids(gateway, refused_units)
assert after == ids, (ids, after)
assert gateway_vips(gateway) == vips, "the refused switch changed the VIPs"
unchanged(before)
administrable(lan)
gateway.succeed("systemctl is-active kea-dhcp4-server.service")

held = int(lan.succeed("grep -c alive /tmp/held.log"))
lan.sleep(3)
assert int(lan.succeed("grep -c alive /tmp/held.log")) > held, "held session stalled"
journal = journal_since(gateway, "keepalived", cursor)
# keepalived reloads for each switch that changes only its configuration: next, the rollback to the previous
# generation, and the switch back from the weak gateway. The bump, and the switch back from it, change its unit,
# so they restart keepalived and log no reload. The refused switch changes neither.
assert journal.count("Reload complete") == 3, journal

assert_no_hot_restarts(gateway)
