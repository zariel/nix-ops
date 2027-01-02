import time

trusted = f"ip netns exec trusted timeout 30 ssh {ssh_options} chris@10.1.2.5 "
oob = f"timeout 30 ssh {ssh_options} chris@10.1.254.50 "


# Both VIPs are off the backup, the state every case starts from and returns to.
def assert_baseline():
    assert gateway_vips(gateway)
    backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
    backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)


# Each NRestarts value is read through systemd, which counts every failed start.
def nftables_restarts():
    return int(gateway.succeed("systemctl show nftables.service -p NRestarts --value").strip())


# Polls without sleeping, so the bound is the clock rather than a poll interval.
def within(seconds, predicate, start, label="condition"):
    while not predicate():
        elapsed = time.monotonic() - start
        if elapsed >= seconds:
            raise AssertionError(f"{label} not met within {seconds} s; {elapsed:.3f} s elapsed")
    return time.monotonic() - start


# The guard stands in for the policy and nothing reaches the gateway's WAN address or the LAN through it.
def assert_guarded(wan_address):
    # A failed connect proves nothing without a path to 10.1.2.5, so reachability is checked before the negative probes.
    administrable(lan)

    table = gateway.succeed("nft list table inet gateway")
    assert "fail-closed guard: policy not loaded" in table, table
    assert "policy_loaded" not in table, table
    for port in (22, 80, 443, 50413):
        isp.fail(f"timeout 3 bash -c 'echo > /dev/tcp/{wan_address}/{port}'")
    lan.fail("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
    # The VIP is on the backup, which does not forward, so this probe goes to the gateway node to test the guard itself.
    assert not trusted_probe_via_gateway_node(lan)


start_all()

# The primary is MASTER on both VLANs and holds both VIPs before any fault is injected.
wait_gateway_ready(gateway)
assert_fixture_ready(gateway, lan)
wait_vips(gateway)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")

# The backup stands by without either VIP.
backup.wait_for_unit("keepalived.service")
# The backup's VRRP waits out vrrp_startup_delay (10 s) before it can take over.
wait_vrrp_standby(backup)

add_trusted_client(lan)
wan_address = gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}' | cut -d/ -f1").strip()

# Baseline: Trusted reaches the ISP, the policy is loaded, and lan routes Trusted through the gateway.
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
gateway.succeed("nft list counter inet gateway policy_loaded")
# Positive control for the gateway-node probe used by assert_guarded: it succeeds while the gateway forwards.
assert trusted_probe_via_gateway_node(lan)
wait_output(
    lan,
    "vtysh -c 'show ip route 10.1.2.0/24'",
    lambda output: "10.254.0.0" in output,
    timeout=120,
)

# T5: the firewall fails at runtime. A failing ExecStartPre makes every nftables start fail.
override_unit(gateway, "nftables.service", "[Service]\nExecStartPre=/run/current-system/sw/bin/false\n", {})
start = time.monotonic()
gateway.fail("systemctl restart nftables.service")

# The backup takes both VIPs within 5 s of the failure, measured before any other check adds time.
within(5, lambda: backup_vips(backup), start)
assert not gateway_vips(gateway)
assert_guarded(wan_address)
lan.wait_until_succeeds("! vtysh -c 'show ip route 10.1.2.0/24' | grep -F 10.254.0.0", timeout=30)

# nftables keeps restarting, so the failure is not a one-off.
n1 = nftables_restarts()
# The restart delay grows to a minute, so wait for the next failed start.
gateway.wait_until_succeeds(f"test $(systemctl show nftables.service -p NRestarts --value) -gt {n1}", timeout=130)
# A hot restart loop also grows NRestarts, so the journal must show no client-requested restart or start-limit failure.
assert_no_hot_restarts(gateway)

# Recovery: the policy loads again by itself, and the gateway takes its VIPs back.
gateway.succeed("rm -r /run/systemd/system.control/nftables.service.d && systemctl daemon-reload")
gateway.wait_until_succeeds("nft list counter inet gateway policy_loaded", timeout=120)
# No preemption delay, so a healthy gateway takes MASTER back at once.
start = time.monotonic()
within(30, lambda: gateway_vips(gateway), start, "gateway holds both VIPs")
wait_vips(gateway, timeout=120)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
wait_output(
    lan,
    "vtysh -c 'show ip route 10.1.2.0/24'",
    lambda output: "10.254.0.0" in output,
    timeout=60,
)

# T7: each forwarding sysctl the check script reads, one at a time. Forwarding off makes the check fail, so the VIPs move; forwarding on returns them.
for path in (
    "net/ipv4/conf/bond0.10/forwarding",
    "net/ipv4/conf/bond0.20/forwarding",
    "net/ipv4/conf/bond0.3001/forwarding",
    "net/ipv6/conf/all/forwarding",
):
    before = gateway.succeed(f"cat /proc/sys/{path}").strip()
    assert before == "1", f"{path} is {before} before the case, expected 1"

    start = time.monotonic()
    write_proc(gateway, path, "0")
    within(5, lambda: backup_vips(backup), start, f"{path}: backup holds both VIPs")
    assert not any(vip_count(gateway, device, cidr) for device, cidr in GATEWAY_VIPS), f"{path}: gateway holds a VIP with forwarding off"

    # No preemption delay, so a healthy gateway takes both VIPs back at once.
    start = time.monotonic()
    write_proc(gateway, path, "1")
    within(30, lambda: gateway_vips(gateway), start, f"{path}: gateway holds both VIPs")
    backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
    backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)
    assert_baseline()

assert_no_hot_restarts(gateway)
assert_no_keepalived_script_errors(gateway)

# The VIPs follow the routing path to the core, so a stopped BGP session hands both VIPs to the backup.
start = time.monotonic()
lan.succeed("systemctl stop frr.service")
gateway.wait_until_succeeds("! vtysh -c 'show bgp neighbors 10.254.0.1' | grep -F 'BGP state = Established'", timeout=30)
within(15, lambda: backup_vips(backup), start, "BGP down: backup holds both VIPs")
assert not any(vip_count(gateway, device, cidr) for device, cidr in GATEWAY_VIPS), "BGP down: gateway holds a VIP"

# Restoring BGP: the session re-establishes, and the gateway reclaims both VIPs, which the backup then releases.
lan.succeed("systemctl start frr.service")
gateway.wait_until_succeeds("vtysh -c 'show bgp neighbors 10.254.0.1' | grep -F 'BGP state = Established'", timeout=120)
start = time.monotonic()
within(30, lambda: gateway_vips(gateway), start, "BGP restored: gateway holds both VIPs")
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)
assert_baseline()

# T8: a check script that cannot run (permissions). keepalived does not run a script it cannot execute: it logs "is not executable ... - disabling" and stops
# tracking it, so the VIPs do not move. The detection is therefore the journal line, which the helper and gateway-boot-ready reject.
gateway.succeed("chmod 0644 /etc/keepalived/gateway-can-route")
gateway.succeed("systemctl reload keepalived.service")
gateway.wait_until_succeeds("journalctl -b -u keepalived --no-pager | grep -F 'is not executable'", timeout=30)
try:
    assert_no_keepalived_script_errors(gateway)
    raise RuntimeError("the keepalived script-error helper did not fire")
except AssertionError:
    pass
# The VIPs stay on the gateway by design: a backup without a WAN is not a better owner. The reclaim unit refuses a keepalived that disabled its check,
# so the deploy is rejected instead and gateway-boot-ready refuses to bless the boot.
assert gateway_vips(gateway), "the VIPs left the gateway while its check script was not executable"
gateway.fail("systemctl restart gateway-vrrp-reclaim.service")

# Restoring the mode and restarting keepalived (a restart forgets the disabled script and its journal line stays for this boot) re-enables the check.
gateway.succeed("chmod 0755 /etc/keepalived/gateway-can-route")
gateway.succeed("systemctl restart keepalived.service")
# The new keepalived invocation has a fresh journal, so the reclaim unit accepts it.
gateway.succeed("systemctl restart gateway-vrrp-reclaim.service")
wait_vips(gateway, timeout=120)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)
assert_baseline()

# T9: a check script that cannot run (capability). Without CAP_SETGID keepalived cannot set the script's group, so it logs "Unable to set uid:gid ... - disabling"
# and stops tracking the script. Like T8 this is rejected at deploy time by the reclaim unit and at boot by gateway-boot-ready, not by moving the VIPs.
override_unit(gateway, "keepalived.service", "[Service]\nCapabilityBoundingSet=\nCapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE\n", {})
gateway.succeed("systemctl restart keepalived.service")
gateway.wait_until_succeeds("journalctl -b -u keepalived --no-pager | grep -F 'Unable to set uid:gid'", timeout=30)
gateway.fail("systemctl restart gateway-vrrp-reclaim.service")

# Removing the drop-in and restarting keepalived restores CAP_SETGID, so the gateway reclaims both VIPs and the backup releases them.
gateway.succeed("rm -r /run/systemd/system.control/keepalived.service.d && systemctl daemon-reload && systemctl restart keepalived.service")
wait_vips(gateway, timeout=120)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)
assert_baseline()

# T6: the firewall fails at boot. The failing ExecStartPre lives in /etc, so it survives the reboot.
gateway.succeed("mkdir -p /etc/systemd/system.control/nftables.service.d && printf '[Service]\\nExecStartPre=/run/current-system/sw/bin/false\\n' > /etc/systemd/system.control/nftables.service.d/50-fail.conf && systemctl daemon-reload")
mac = gateway.succeed("cat /sys/class/net/wan0/address").strip()
gateway.shutdown()
# The capture starts after the old boot is gone, so only the new boot's frames are in it.
isp.succeed("pkill tcpdump || true")
isp.succeed("tcpdump -U -i eth1 -n -w /tmp/boot.pcap >/dev/null 2>&1 &")
isp.wait_until_succeeds("test -s /tmp/boot.pcap")
gateway.start()
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("systemctl is-active systemd-networkd.service")
gateway.wait_until_succeeds("test $(systemctl show nftables.service -p NRestarts --value) -ge 2", timeout=120)
gateway.sleep(30)

# Only the DHCP client's and ARP's frames may leave wan0 while the guard stands in.
assert_guarded(wan_address)
isp.succeed("pkill tcpdump")
isp.sleep(1)
other = isp.succeed(f"tcpdump -r /tmp/boot.pcap -n -e -vv 'ether src {mac} and not arp and not (udp src port 68 and udp dst port 67)' 2>/dev/null").strip()
assert other == "", other
dhcp = int(isp.succeed(f"tcpdump -r /tmp/boot.pcap -n -e 'ether src {mac} and udp src port 68 and udp dst port 67' 2>/dev/null | wc -l").strip())
# wan0 is still raised behind the guard, so the DHCP client keeps working.
assert dhcp > 0, dhcp

# The policy never loads, so the backup holds both VIPs and the gateway holds neither.
assert backup_vips(backup)
assert not gateway_vips(gateway)
# While nftables cannot load its policy the boot is not counted as good: the unit waits, it does not fail.
state = unit_state(gateway, "gateway-boot-ready.service")
assert state == "activating", f"gateway-boot-ready.service is {state}, expected activating while nftables cannot load its policy"
n1 = nftables_restarts()
# The restart delay grows to a minute, so wait for the next failed start.
gateway.wait_until_succeeds(f"test $(systemctl show nftables.service -p NRestarts --value) -gt {n1}", timeout=130)
assert_no_hot_restarts(gateway)

# Recovery without a reboot: the policy loads and the gateway reclaims its VIPs.
gateway.succeed("rm -r /etc/systemd/system.control/nftables.service.d && systemctl daemon-reload")
gateway.wait_until_succeeds("nft list counter inet gateway policy_loaded", timeout=150)
# Once nftables succeeds on retry, the boot counts as good without a reboot.
gateway.wait_until_succeeds("systemctl is-active gateway-boot-ready.service", timeout=120)
wait_vips(gateway, timeout=120)
administrable(lan)
assert_baseline()
# The boot journal from this boot is the last one checked before T12 reboots the gateway.
assert_no_hot_restarts(gateway)

# T12: sops fails. The age key is corrupted, so sops-install-secrets cannot decrypt.
units = [
    "systemd-networkd.service",
    "keepalived.service",
    "kea-dhcp4-server.service",
    "frr.service",
]
ids = invocation_ids(gateway, units)
original_key = gateway.succeed("cat /var/lib/sops-test/age-key.txt")
gateway.succeed("echo not-an-age-key > /var/lib/sops-test/age-key.txt")
gateway.execute("systemctl restart sops-install-secrets.service")
result = gateway.succeed("systemctl show -p Result --value sops-install-secrets.service").strip()
assert result == "exit-code", result

# Nothing else moved: no unit restarted, the gateway still holds its VIPs, and administration and forwarding work.
assert invocation_ids(gateway, units) == ids, (ids, invocation_ids(gateway, units))
assert gateway_vips(gateway)
administrable(lan)
lan.succeed("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")

# Reboot with the corrupt key: secrets are not needed for routing, DHCP, addressing or administration, so a broken sops must not stop any of them.
gateway.shutdown()
gateway.start()
wait_gateway_ready(gateway)
assert_fixture_ready(gateway, lan)
lan.wait_until_succeeds(trusted + "'sudo -n id -u | grep -x 0'", timeout=180)
lan.wait_until_succeeds(oob + "'sudo -n id -u | grep -x 0'", timeout=180)
wait_vips(gateway, timeout=180)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.", timeout=180)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=180)
lan.wait_until_succeeds("ip netns exec trusted python /etc/gateway-dhcp.py trusted", timeout=120)
for unit in units:
    gateway.succeed(f"systemctl is-active {unit}")

# Repair only the key. The installer retries independently of consumers.
ids = invocation_ids(gateway, units)
gateway.fail("ip link show wg01")
gateway.succeed(f"printf %s {quote(original_key)} > /var/lib/sops-test/age-key.txt && chmod 0600 /var/lib/sops-test/age-key.txt")
gateway.wait_until_succeeds("systemctl is-active sops-install-secrets.service", timeout=120)
gateway.succeed("test -s /run/secrets/gateway-ddns")
gateway.wait_until_succeeds('wg show wg01 public-key | grep -Fx "$(wg pubkey < /run/secrets/gateway-wireguard)"', timeout=30)
assert invocation_ids(gateway, units) == ids
# bind and the other units that need secrets recover on their own once sops works again (bind used to be left permanently failed by a start limit).
gateway.wait_until_succeeds("systemctl is-active bind.service", timeout=120)
gateway.wait_until_succeeds("systemctl --failed --no-legend | wc -l | grep -x 0", timeout=60)
