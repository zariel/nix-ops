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


administrable()
before = observe()
# VRRP state changes after this point would mean a deploy moved the VIPs.
cursor = gateway.succeed("journalctl -u keepalived -n 0 --show-cursor --no-pager").strip().split("cursor: ")[-1]
# An administrator's session that is open during the deploy must survive it.
lan.succeed(f"ip netns exec trusted ssh {options} chris@10.1.2.5 'while sleep 1; do echo alive; done' >/tmp/held.log 2>&1 &")
lan.wait_until_succeeds("grep -q alive /tmp/held.log")

deploy("/run/booted-system/specialisation/next")
gateway.succeed("nft list table inet deploy_probe; ip -4 addr show dev probe0 | grep -F 192.0.2.1")
unchanged(before)
administrable()

# Magic rollback reactivates the previous generation the same way.
deploy("/run/booted-system")
gateway.fail("nft list table inet deploy_probe")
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
assert journal.count("Reload complete") == 2, journal
assert "STATE" not in journal, journal
