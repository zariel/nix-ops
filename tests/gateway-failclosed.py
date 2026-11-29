import time

# -n: see gateway-hardening.py; without it ssh can swallow the driver's next command.
options = "-n -F /dev/null -i /etc/test-ssh-key -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=5"
trusted = f"ip netns exec trusted timeout 30 ssh {options} chris@10.1.2.5 "
oob = f"timeout 30 ssh {options} chris@10.1.254.50 "


# SSH administration must work from Trusted and from the out-of-band network.
def administrable():
    lan.succeed(trusted + "'sudo -n id -u | grep -x 0'")
    lan.succeed(oob + "'sudo -n id -u | grep -x 0'")


# The gateway holds both VIPs on its client VLAN interfaces.
def gateway_has_vips():
    return (
        gateway.execute("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24")[0] == 0
        and gateway.execute("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24")[0] == 0
    )


# The backup holds both VIPs on its Trusted and Servers interfaces.
def backup_has_vips():
    return (
        backup.execute("ip -4 addr show dev trusted | grep -F 10.1.2.1/24")[0] == 0
        and backup.execute("ip -4 addr show dev servers | grep -F 10.1.1.1/24")[0] == 0
    )


# Both VIPs are off the backup, the state every case starts from and returns to.
def assert_baseline():
    assert gateway_has_vips()
    backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
    backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -F 10.1.1.1/24", timeout=60)


# Each NRestarts value is read through systemd, which counts every failed start.
def nftables_restarts():
    return int(gateway.succeed("systemctl show nftables.service -p NRestarts --value").strip())


# Polls without sleeping, so the bound is the clock rather than a poll interval.
def within(seconds, predicate, start):
    while not predicate():
        elapsed = time.monotonic() - start
        if elapsed >= seconds:
            raise AssertionError(f"condition not met within {seconds} s; {elapsed:.3f} s elapsed")
    return time.monotonic() - start


# The guard stands in for the policy and nothing reaches the gateway's WAN address or the LAN through it.
def assert_guarded(wan_address):
    table = gateway.succeed("nft list table inet gateway")
    assert "fail-closed guard: policy not loaded" in table, table
    assert "policy_loaded" not in table, table
    for port in (22, 80, 443, 50413):
        isp.fail(f"timeout 3 bash -c 'echo > /dev/tcp/{wan_address}/{port}'")
    lan.fail("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
    administrable()


start_all()

# The primary is MASTER on both VLANs and holds both VIPs before any fault is injected.
gateway.wait_until_succeeds("systemctl is-active keepalived.service")
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'")

# The backup stands by without either VIP.
backup.wait_for_unit("keepalived.service")
# The backup's VRRP waits out vrrp_startup_delay (10 s) before it can take over.
backup.sleep(12)
assert not backup_has_vips()

lan.succeed("ip netns add trusted; ip link add peer link eth1 type vlan id 20; ip link set peer netns trusted; ip -n trusted link set lo up; ip -n trusted link set peer up; ip -n trusted addr add 10.1.2.10/24 dev peer; ip -n trusted route add default via 10.1.2.1")
wan_address = gateway.succeed("ip -4 -o addr show dev wan0 | awk '{print $4}' | cut -d/ -f1").strip()

# Baseline: Trusted reaches the ISP, the policy is loaded, and lan routes Trusted through the gateway.
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
gateway.succeed("nft list counter inet gateway policy_loaded")
lan.wait_until_succeeds("vtysh -c 'show ip route 10.1.2.0/24' | grep -F 10.254.0.0", timeout=120)

# T5: the firewall fails at runtime. A failing ExecStartPre makes every nftables start fail.
gateway.succeed("mkdir -p /run/systemd/system.control/nftables.service.d && printf '[Service]\\nExecStartPre=/run/current-system/sw/bin/false\\n' > /run/systemd/system.control/nftables.service.d/50-fail.conf && systemctl daemon-reload")
start = time.monotonic()
gateway.fail("systemctl restart nftables.service")

# The backup takes both VIPs within 5 s of the failure, measured before any other check adds time.
within(5, backup_has_vips, start)
assert not gateway_has_vips()
assert_guarded(wan_address)
lan.wait_until_succeeds("! vtysh -c 'show ip route 10.1.2.0/24' | grep -F 10.254.0.0", timeout=30)

# nftables keeps restarting, so the failure is not a one-off.
n1 = nftables_restarts()
# The restart delay grows to a minute, so wait for the next failed start.
gateway.wait_until_succeeds(f"test $(systemctl show nftables.service -p NRestarts --value) -gt {n1}", timeout=130)

# Recovery: the policy loads again by itself, and the gateway takes its VIPs back.
gateway.succeed("rm -r /run/systemd/system.control/nftables.service.d && systemctl daemon-reload")
gateway.wait_until_succeeds("nft list counter inet gateway policy_loaded", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
lan.wait_until_succeeds("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")
lan.wait_until_succeeds("vtysh -c 'show ip route 10.1.2.0/24' | grep -F 10.254.0.0", timeout=60)

# T7: forwarding off on a client VLAN. The VIPs are held only while forwarding is on.
start = time.monotonic()
gateway.succeed("sysctl -w net/ipv4/conf/bond0.20/forwarding=0")
within(5, backup_has_vips, start)
assert not gateway_has_vips()

# Forwarding returns: the gateway reclaims both VIPs and the backup releases them.
gateway.succeed("sysctl -w net/ipv4/conf/bond0.20/forwarding=1")
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -F 10.1.2.1/24", timeout=60)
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
assert backup_has_vips()
assert not gateway_has_vips()
# While nftables cannot load its policy the boot is not counted as good: the unit waits, it does not fail.
gateway.fail("systemctl is-active gateway-boot-ready.service")
n1 = nftables_restarts()
# The restart delay grows to a minute, so wait for the next failed start.
gateway.wait_until_succeeds(f"test $(systemctl show nftables.service -p NRestarts --value) -gt {n1}", timeout=130)

# Recovery without a reboot: the policy loads and the gateway reclaims its VIPs.
gateway.succeed("rm -r /etc/systemd/system.control/nftables.service.d && systemctl daemon-reload")
gateway.wait_until_succeeds("nft list counter inet gateway policy_loaded", timeout=150)
# Once nftables succeeds on retry, the boot counts as good without a reboot.
gateway.wait_until_succeeds("systemctl is-active gateway-boot-ready.service", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=120)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=120)
administrable()
assert_baseline()

# T12: sops fails. The age key is corrupted, so sops-install-secrets cannot decrypt.
def invocations():
    # InvocationID changes whenever a unit is restarted, so equal IDs show nothing restarted.
    return {
        unit: gateway.succeed(f"systemctl show {unit} -p InvocationID --value").strip()
        for unit in (
            "systemd-networkd.service",
            "keepalived.service",
            "kea-dhcp4-server.service",
            "frr.service",
        )
    }


ids = invocations()
gateway.succeed("echo not-an-age-key > /var/lib/sops-test/age-key.txt")
gateway.execute("systemctl restart sops-install-secrets.service")
gateway.fail("systemctl is-active sops-install-secrets.service")

# Nothing else moved: no unit restarted, the gateway still holds its VIPs, and administration and forwarding work.
assert invocations() == ids, (ids, invocations())
assert gateway_has_vips()
administrable()
lan.succeed("ip netns exec trusted timeout 3 bash -c 'echo > /dev/tcp/198.18.0.1/443'")

# Reboot with the corrupt key: secrets are not needed for routing, DHCP, addressing or administration, so a broken sops must not stop any of them.
gateway.shutdown()
gateway.start()
gateway.wait_for_unit("sshd.service")
lan.wait_until_succeeds(trusted + "'sudo -n id -u | grep -x 0'", timeout=180)
lan.wait_until_succeeds(oob + "'sudo -n id -u | grep -x 0'", timeout=180)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep -F 10.1.2.1/24", timeout=180)
gateway.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep -F 10.1.1.1/24", timeout=180)
assert not backup_has_vips()
gateway.wait_until_succeeds("ip -4 addr show dev wan0 | grep -F 198.18.0.", timeout=180)
gateway.wait_until_succeeds("ip route show default | grep 'via 198.18.0.1 dev wan0'", timeout=180)
lan.wait_until_succeeds("ip netns exec trusted python /etc/gateway-dhcp.py trusted", timeout=120)
for unit in (
    "systemd-networkd.service",
    "keepalived.service",
    "kea-dhcp4-server.service",
    "frr.service",
):
    gateway.succeed(f"systemctl is-active {unit}")
