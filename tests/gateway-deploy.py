import re
import shlex

start_all()
gateway.wait_until_succeeds("systemctl is-active keepalived.service")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")
gateway.wait_for_unit("sshd.service")

lan.succeed("ip netns add trusted; ip link add peer link eth1 type vlan id 20; ip link set peer netns trusted; ip -n trusted link set lo up; ip -n trusted link set peer up; ip -n trusted addr add 10.1.2.10/24 dev peer; ip -n trusted route add default via 10.1.2.1")
# -n: see gateway-hardening.py; without it ssh can swallow the driver's next command.
options = "-n -F /dev/null -i /etc/test-ssh-key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=5"
trusted = f"ip netns exec trusted timeout 30 ssh {options} chris@10.1.2.5 "
oob = f"timeout 30 ssh {options} chris@10.1.254.50 "


def administrable():
    lan.succeed(trusted + "'sudo -n id -u | grep -x 0'")
    lan.succeed(oob + "'sudo -n id -u | grep -x 0'")


def observe():
    return {
        "wan": gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}'").strip(),
        "default": gateway.succeed("ip route show default").strip(),
        "keepalived": gateway.succeed("systemctl show keepalived -p MainPID --value").strip(),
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


def invocations(units):
    # Maps each unit to its InvocationID, which changes only when the unit is restarted.
    return {unit: gateway.succeed(f"systemctl show {unit} -p InvocationID --value").strip() for unit in units}


def main_pid(unit):
    return gateway.succeed(f"systemctl show {unit} -p MainPID --value").strip()


def cursor_of(unit):
    # The journal position after which a later check reads only what a deploy logged.
    return gateway.succeed(f"journalctl -u {unit} -n 0 --show-cursor --no-pager").strip().split("cursor: ")[-1]


def journal_since(unit, cursor):
    return gateway.succeed(f"journalctl -u {unit} --after-cursor {shlex.quote(cursor)} --no-pager")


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


administrable()
before = observe()
# VRRP state changes after this point would mean a deploy moved the VIPs.
cursor = gateway.succeed("journalctl -u keepalived -n 0 --show-cursor --no-pager").strip().split("cursor: ")[-1]
# An administrator's session that is open during the deploy must survive it.
lan.succeed(f"ip netns exec trusted ssh {options} chris@10.1.2.5 'while sleep 1; do echo alive; done' >/tmp/held.log 2>&1 &")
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
ids_before = invocations(units)
gateway.succeed("(ip monitor address link route > /tmp/deploy-monitor.log 2>&1 &)")
lan.succeed("ip netns exec trusted ping -i 0.2 -c 300 198.18.0.1 > /tmp/ping.log 2>&1 &")

next_cursor = cursor_of("keepalived")
deploy("/run/booted-system/specialisation/next")
gateway.succeed("nft list table inet deploy_probe; ip -4 addr show dev probe0 | grep -F 192.0.2.1")
unchanged(before)
administrable()

# The units reload or are left alone, so none of them restarts.
ids_after = invocations(units)
assert ids_after == ids_before, (ids_before, ids_after)

# keepalived reloads its configuration once, and the reload changes no VRRP state.
gateway.wait_until_succeeds(
    f"journalctl -u keepalived --after-cursor {shlex.quote(next_cursor)} --no-pager | grep -c 'Reload complete' | grep -qx 1",
    timeout=30,
)
assert "STATE" not in journal_since("keepalived.service", next_cursor)

# The next generation's extra addresses and FRR network statement are applied.
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.254", timeout=30)
gateway.succeed("ip -4 addr show dev bond0.40 | grep -F 10.1.3.200")
lan.wait_until_succeeds("vtysh -c 'show ip route 192.0.2.1/32' | grep -F 10.254.0.0", timeout=60)

# Magic rollback reactivates the previous generation the same way, and removes what the next generation added.
deploy("/run/booted-system")
gateway.fail("nft list table inet deploy_probe")
gateway.wait_until_succeeds("! ip -4 addr show dev bond0.20 | grep -F 10.1.2.254", timeout=30)
lan.wait_until_succeeds("! vtysh -c 'show ip route 192.0.2.1/32' | grep -F 10.254.0.0", timeout=60)
unchanged(before)
administrable()
assert invocations(units) == ids_before, (ids_before, invocations(units))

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
# gives systemd-networkd and link-configured@ an environment variable. Keepalived and FRR reload in place,
# the link services are not restarted, and systemd-networkd restarts only because its unit changed.
keepalived_pid = main_pid("keepalived.service")
frr_pid = main_pid("frr.service")
ids_bump_before = invocations(units + ["systemd-networkd.service"])
bump_cursor = cursor_of("keepalived")
gateway.succeed("(ip monitor address link route > /tmp/deploy-monitor-bumped.log 2>&1 &)")

status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bumped/bin/switch-to-configuration test 2>&1"))
assert status == 0, output
gateway.succeed("pkill -f 'ip monitor'")
unchanged(before)
administrable()

assert main_pid("keepalived.service") == keepalived_pid, "keepalived was restarted by the bump"
assert main_pid("frr.service") == frr_pid, "frr was restarted by the bump"
ids_bumped = invocations(units + ["systemd-networkd.service"])
assert ids_bumped["systemd-networkd.service"] != ids_bump_before["systemd-networkd.service"], ids_bumped

# chronyd and Kea are reported rather than asserted, since their package change may restart them.
for unit in units:
    if unit in ("chronyd.service", "kea-dhcp4-server.service"):
        print(f"{unit}: {ids_bump_before[unit]} -> {ids_bumped[unit]}")
        continue
    assert ids_bumped[unit] == ids_bump_before[unit], (unit, ids_bump_before[unit], ids_bumped[unit])

# The switch leaves the link services running and says so.
assert re.search(r"NOT restarting the following changed units:[^\n]*link-configured@", output), output
bumped_monitor = gateway.succeed("cat /tmp/deploy-monitor-bumped.log")
assert not address_deletions(bumped_monitor, ["wan0"]), bumped_monitor
assert "STATE" not in journal_since("keepalived.service", bump_cursor)

deploy("/run/booted-system")
unchanged(before)
administrable()

# The pre-switch check refuses the switch before activation, which replaces a failure during activation.
ids = {unit: gateway.succeed(f"systemctl show {unit} -p InvocationID --value").strip() for unit in ("keepalived.service", "frr.service", "systemd-networkd.service", "kea-dhcp4-server.service", "nftables.service", "gateway-guard.service", "link-configured@wan0.service")}
# Counters tick with background traffic, so compare the table without their values.
normalise = "sed -E 's/packets [0-9]+ bytes [0-9]+/packets N bytes N/'"
policy = gateway.succeed(f"nft list table inet gateway | {normalise}")
status, output = lan.execute(trusted + shlex.quote("sudo -n /run/booted-system/specialisation/bad-firewall/bin/switch-to-configuration test 2>&1"))
assert status != 0 and "Pre-switch check 'gateway-ruleset' failed" in output, output
gateway.succeed("nft list counter inet gateway policy_loaded")
assert gateway.succeed(f"nft list table inet gateway | {normalise}") == policy
assert {unit: gateway.succeed(f"systemctl show {unit} -p InvocationID --value").strip() for unit in ids} == ids
unchanged(before)
administrable()

held = int(lan.succeed("grep -c alive /tmp/held.log"))
lan.sleep(3)
assert int(lan.succeed("grep -c alive /tmp/held.log")) > held, "held session stalled"
journal = gateway.succeed(f"journalctl -u keepalived --after-cursor {shlex.quote(cursor)} --no-pager")
# keepalived reloads once for each switch that changes its unit or configuration: next, back, bumped and back.
# The refused switch changes neither, so it adds no reload.
assert journal.count("Reload complete") == 4, journal
assert "STATE" not in journal, journal
