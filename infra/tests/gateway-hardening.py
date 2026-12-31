import json
import shlex

def kernel_warning(marker):
    # Netfilter emits real kern.warning records; userspace kmsg writes use LOG_USER.
    gateway.succeed("nft add table inet hardening_probe")
    gateway.succeed("nft 'add chain inet hardening_probe output { type filter hook output priority -10; }'")
    gateway.succeed("nft " + shlex.quote(f'add rule inet hardening_probe output ip daddr 127.0.0.1 icmp type echo-request log prefix "{marker}" level warn'))
    gateway.succeed("ping -c 1 127.0.0.1")
    gateway.succeed("nft delete table inet hardening_probe")


start_all()
wait_gateway_ready(gateway)
assert_fixture_ready(gateway, lan)
units = [
    "systemd-networkd", "systemd-resolved", "frr", "keepalived", "bind",
    "kea-dhcp4-server", "kea-dhcp-ddns-server", "atftpd", "discovery-reflector",
    "chronyd", "syslog", "prometheus-node-exporter", "sshd", "gateway-cake",
    "spamhaus-drop", "matchbox", "gateway-netconsole",
]
for unit in units:
    gateway.wait_for_unit(unit + ".service")
# Observe bound sockets so a wildcard listener cannot satisfy endpoint checks.
listeners = gateway.succeed("ss -H -lntup").splitlines()
for process, port, expected in (
    ("matchbox", 80, {"10.5.0.8:80"}),
    ("atftpd", 69, {"10.5.0.9:69"}),
    ("chronyd", 123, {"10.5.0.10:123"}),
    ("node_exporter", 9100, {"10.5.0.11:9100"}),
    ("named", 53, {"127.0.0.1:53", "10.5.0.53:53"}),
):
    actual = {line.split()[4] for line in listeners if f'("{process}",' in line and line.split()[4].endswith(f":{port}")}
    assert actual == expected, (process, actual, expected)

gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep '198.18.0.'")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")
gateway.succeed("test -s /var/lib/frr/pimd.db; hostname -s | grep -x gateway")
gateway.wait_until_succeeds("ip route get 10.45.0.2 | grep 'via 10.254.0.1'", timeout=60)

# The sandboxed chronyd authenticates an upstream through the firewall and selects it.
gateway.wait_until_succeeds("chronyc -c -n sources | grep -F '^,*,198.18.0.1,'", timeout=150)
gateway.succeed("chronyc -c -n authdata | grep '^198.18.0.1,NTS,'")

# Unsolicited WAN connections are dropped and logged off the box.
wan_address = gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}' | cut -d/ -f1").strip()
isp.fail(f"timeout 3 bash -c 'echo > /dev/tcp/{wan_address}/22'")
lan.wait_until_succeeds("grep 'gateway-wan-drop: .*DPT=22' /run/log-collector/messages", timeout=60)

# The sandboxed ddclient publishes wan0's address with the sops token, which
# systemd hands it as a credential while /run/secrets stays hidden.
wan_address = gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}' | cut -d/ -f1").strip()
token = gateway.succeed("cat /run/secrets/gateway-cloudflare").strip()
isp.wait_for_open_port(443, "198.18.0.1")
gateway.wait_until_succeeds("ip route get 10.254.53.0 | grep 10.254.0.1")
lan.wait_until_succeeds("dig @10.254.53.0 +short vpn.cbannister.casa SOA | grep ns.example")
gateway.succeed("systemctl start ddclient.service")
assert lan.succeed("dig @10.254.53.0 +short vpn.cbannister.casa A").strip() == wan_address
requests = [json.loads(line) for line in isp.succeed("cat /run/fake-cloudflare/requests").splitlines()]
updates = [request for request in requests if request["method"] == "PATCH"]
assert updates == [{
    "method": "PATCH",
    "path": "/client/v4/zones/zone1/dns_records/record1",
    "authorization": f"Bearer {token}",
    "body": {"content": wan_address},
}], requests

add_trusted_client(lan)
lan.wait_until_succeeds("ip netns exec trusted curl -fsS --max-time 2 http://10.5.0.8/assets/probe | grep hardened-boot-assets")

# The packet filter fails closed in place, forwarding stays on.
gateway.succeed("nft list counter inet gateway policy_loaded")
gateway.succeed("sysctl -n net.ipv4.conf.all.forwarding | grep -x 1")
gateway.succeed("sysctl -n net.ipv6.conf.all.forwarding | grep -x 1")
lan.succeed("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")

gateway.succeed("systemctl stop nftables.service")
gateway.succeed("sysctl -n net.ipv4.conf.all.forwarding | grep -x 1")
gateway.succeed("sysctl -n net.ipv6.conf.all.forwarding | grep -x 1")
table = gateway.succeed("nft list table inet gateway")
assert "fail-closed guard: policy not loaded" in table, table
assert "policy_loaded" not in table, table
gateway.fail("nft list counter inet gateway policy_loaded")
isp.fail(f"timeout 3 bash -c 'echo > /dev/tcp/{wan_address}/22'")
lan.fail("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
# The guard keeps wan0 up with its lease. The renewal is a unicast or broadcast
# DHCP client exchange, which only the guard's wan0 DHCP rules allow.
gateway.succeed("ip link show wan0 | grep 'state UP'")
gateway.succeed("ip -4 addr show dev wan0 | grep -F 198.18.0.")
requests = int(isp.succeed("journalctl -u dnsmasq --no-pager | grep -c DHCPREQUEST || true").strip())
gateway.succeed("networkctl renew wan0")
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")
isp.wait_until_succeeds(f"test $(journalctl -u dnsmasq --no-pager | grep -c DHCPREQUEST) -gt {requests}")

gateway.succeed("systemctl start nftables.service")
gateway.succeed("nft list counter inet gateway policy_loaded")
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")

# The pre-switch check loads each ruleset into the running kernel with --check, so a broken file is rejected before any activation.
# The files are read from the generated pre-switch script, so the test cannot check a different file than the switch does.
line = gateway.succeed("grep gateway-ruleset-check /etc/gateway-preswitch-check").strip()
assert len(line.split()) == 3, line
_, rules, guard_file = line.split()
gateway.succeed("command -v gateway-ruleset-check")
gateway.succeed(f"gateway-ruleset-check {rules} {guard_file}")
gateway.succeed(f"grep -F 'counter policy_loaded' {rules}")
gateway.fail(f"grep -F 'policy_loaded' {guard_file}")
gateway.succeed(f"grep -F 'fail-closed guard: policy not loaded' {guard_file}")
gateway.succeed("printf 'table inet gateway { chain x { type filter hook input priority 0; policy drop; bogus } }\\n' > /tmp/invalid.nft")
gateway.fail("gateway-ruleset-check /tmp/invalid.nft")
gateway.succeed("nft list counter inet gateway policy_loaded")

lan.succeed("ip netns exec trusted python /etc/gateway-dhcp.py trusted")
lan.succeed("ip netns exec trusted tftp -g -r probe -l /tmp/tftp-probe 10.5.0.9; grep hardened-tftp /tmp/tftp-probe")
_, upload_output = lan.execute("ip netns exec trusted tftp -p -l /tmp/tftp-probe -r forbidden 10.5.0.9 2>&1")
assert "server error:" in upload_output, upload_output
gateway.fail("test -e /var/lib/tftpboot/forbidden")

lan.succeed("ip netns exec trusted python -c " + shlex.quote('import socket; s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); s.settimeout(3); s.sendto(bytes([0x23])+bytes(47),("10.5.0.10",123)); response=s.recv(512); assert len(response)>=48 and response[0]&7==4'))
gateway.succeed('curl -fsS http://10.5.0.11:9100/metrics | grep "^node_timex_offset_seconds"')
# Failed units are visible to monitoring.
gateway.succeed("curl -fsS http://10.5.0.11:9100/metrics | grep -F 'node_systemd_unit_state{name=\"nftables.service\",state=\"active\"' | grep ' 1$'")

# Verify the live process identity and mount protections through the kernel.
for unit in ("atftpd", "syslog", "discovery-reflector"):
    pid = gateway.succeed(f"systemctl show {unit} -p MainPID --value").strip()
    status = gateway.succeed(f"cat /proc/{pid}/status")
    uid = next(line.split()[1] for line in status.splitlines() if line.startswith("Uid:"))
    assert uid != "0", (unit, status)
    gateway.fail(f"nsenter -t {pid} -m -- sh -c 'echo forbidden > /etc/sandbox-probe'")
    capabilities = int(next(line.split()[1] for line in status.splitlines() if line.startswith("CapEff:")), 16)
    assert not capabilities & ((1 << 12) | (1 << 21)), (unit, capabilities)
pid = gateway.succeed("systemctl show matchbox -p MainPID --value").strip()
gateway.fail(f"nsenter -t {pid} -m -- touch /var/lib/matchbox/forbidden")

# Console-level kernel messages leave by netconsole, which bypasses userspace.
gateway.wait_until_succeeds("journalctl -u gateway-netconsole | grep 'netconsole armed'", timeout=60)
gateway.succeed("echo '<2>gateway-netconsole-probe' > /dev/kmsg")
lan.wait_until_succeeds("grep gateway-netconsole-probe /run/log-collector/netconsole", timeout=30)

# The forwarding daemon must still deliver real kernel warnings as a non-root user.
kernel_warning("gateway-hardening-log")
lan.wait_until_succeeds("grep gateway-hardening-log /run/log-collector/messages", timeout=60)

# Preserve administrative privilege transitions and sandboxed Nix builds.
# The driver's shell gives commands its own command stream, /dev/hvc0, as
# stdin. Without -n, ssh keeps reading it after closing stdout and can swallow
# the driver's next line, the exit-status query, which hangs the step.
ssh = f"ip netns exec trusted ssh {ssh_options} chris@10.1.2.5 "
lan.succeed(ssh + "'sudo -n id -u | grep -x 0'")
# Logins are recorded off the box.
lan.wait_until_succeeds("grep 'Accepted publickey for chris' /run/log-collector/messages", timeout=60)
lan.succeed(ssh + "'printf uploaded-asset > /var/lib/gateway/matchbox/assets/uploaded; chmod 0644 /var/lib/gateway/matchbox/assets/uploaded'")
lan.succeed("ip netns exec trusted curl -fsS --max-time 2 http://10.5.0.8/assets/uploaded | grep -x uploaded-asset")
lan.succeed(ssh + shlex.quote("nix-build /etc/gateway-build.nix --no-out-link --option sandbox true --option substituters '' --option builders '' > /tmp/build-result 2>/tmp/build-log || { cat /tmp/build-log; exit 1; }"))
output = gateway.succeed("cat /tmp/build-result").strip()
assert output.startswith("/nix/store/") and "\n" not in output
gateway.succeed(f"grep -x sandbox-build {output}")

gateway.fail("runuser -u matchbox -- nix-store --add /etc/hostname")

# A killed application recovers without affecting routing or DHCP.
gateway.succeed("systemctl kill --signal=KILL matchbox.service")
lan.wait_until_succeeds("ip netns exec trusted curl -fsS --max-time 2 http://10.5.0.8/assets/probe | grep hardened-boot-assets")
gateway.succeed("systemctl restart systemd-networkd; systemctl reload nftables; systemctl restart kea-dhcp4-server syslog")
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")
lan.succeed("ip netns exec trusted python /etc/gateway-dhcp.py trusted")
lan.succeed(ssh + "'sudo -n id -u | grep -x 0'")
kernel_warning("gateway-hardening-after-restart")
lan.wait_until_succeeds("grep gateway-hardening-after-restart /run/log-collector/messages")

# Read enforced cgroup limits, not just the unit's configured values.
control_group = gateway.succeed("systemctl show matchbox -p ControlGroup --value").strip()
limit = gateway.succeed(f"cat /sys/fs/cgroup{control_group}/memory.max").strip()
assert limit != "max" and int(limit) <= 256 * 1024 * 1024
quota, period = gateway.succeed(f"cat /sys/fs/cgroup{control_group}/cpu.max").split()
assert quota != "max" and int(quota) <= int(period)
# The routing, VRRP, DHCP and SSH daemons run in critical.slice, outside the
# slices systemd-oomd manages, and the kernel OOM killer takes them last.
# sshd's listener lowers its own score to -1000 and restores -900 for sessions.
for unit, score in (
    ("systemd-networkd", "-900"), ("keepalived", "-900"), ("frr", "-900"),
    ("kea-dhcp4-server", "-900"), ("sshd", "-1000"),
):
    group = gateway.succeed(f"systemctl show {unit} -p ControlGroup --value").strip()
    assert group.startswith("/critical.slice/"), (unit, group)
    pid = gateway.succeed(f"systemctl show {unit} -p MainPID --value").strip()
    actual = gateway.succeed(f"cat /proc/{pid}/oom_score_adj").strip()
    assert actual == score, (unit, actual)
gateway.succeed("oomctl | grep -F /system.slice")
gateway.fail("oomctl | grep -F /critical.slice")

print(gateway.succeed("systemctl --failed --no-pager"))
for unit in units:
    gateway.succeed(f"systemctl is-active {unit}.service")
assert_no_hot_restarts(gateway)
