import json

start_all()
primary.wait_until_succeeds("systemctl is-active keepalived.service")
primary.wait_for_unit("frr.service")
primary.wait_for_unit("prometheus-node-exporter.service")
primary.succeed("ss -H -lnt | grep -F '10.5.0.11:9100 '")
primary.fail("ss -H -lnt | grep -E '0.0.0.0:9100|\\[::\\]:9100'")
primary.succeed("curl -fsS http://10.5.0.11:9100/metrics | grep '^node_uname_info'")
core.wait_for_unit("frr.service")
core.wait_for_unit("http.service")
backup.wait_for_unit("frr.service")

client.succeed("ip link add trusted link eth1 type vlan id 20; ip link set trusted up")
client.succeed("ip addr add 10.1.2.10/24 dev trusted; ip route add default via 10.1.2.1")
client.succeed("ip -6 addr add fd74:f571:d3bd:20::10/64 dev trusted nodad; ip -6 route add default via fd74:f571:d3bd:20::1")


def owns(machine, interface, vip="10.1.2.1"):
    addresses = json.loads(machine.succeed(f"ip -j -4 addr show dev {interface}"))
    return any(a["local"] == vip for a in addresses[0]["addr_info"])


def path(next_hop):
    core.wait_until_succeeds(f"ip route get 10.1.2.10 | grep 'via {next_hop} '", timeout=30)
    core.wait_until_succeeds(f"ip route get 10.1.1.10 | grep 'via {next_hop} '", timeout=30)
    client.wait_until_succeeds("curl -fsS --connect-timeout 1 --max-time 2 http://10.254.253.53:53", timeout=30)


primary.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep '10.1.2.1/24'")
primary.succeed("ip -4 addr show dev bond0.20 | grep '10.1.2.5/32'")
primary.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep '10.1.1.1/24'")
primary.succeed("ip -4 addr show dev bond0.10 | grep '10.1.1.5/32'")
path("10.254.0.0")
backup.succeed("systemctl start keepalived")
backup.wait_for_unit("keepalived.service")
backup.sleep(3)
assert not owns(backup, "trusted")
assert not owns(backup, "servers", "10.1.1.1")

# Networkd must preserve keepalived's address when its configuration is reapplied.
primary.succeed("networkctl reload; networkctl reconfigure bond0.20 bond0.10")
assert owns(primary, "bond0.20")
assert owns(primary, "bond0.10", "10.1.1.1")
path("10.254.0.0")

# Native transit tracking releases both VIP ownership and BGP origination, and
# the sync group moves both VIPs together.
primary.succeed("ip link set bond0.3001 down")
backup.wait_until_succeeds("ip -4 addr show dev trusted | grep '10.1.2.1/24'")
backup.wait_until_succeeds("ip -4 addr show dev servers | grep '10.1.1.1/24'")
assert not owns(primary, "bond0.20")
assert not owns(primary, "bond0.10", "10.1.1.1")
path("10.254.0.8")

# A primary that can route reclaims the VIPs within seconds. Forwarding off on
# transit fails its health check, so the backup keeps the VIPs while the primary's
# BGP session to the core is up.
transit_forwarding = "/proc/sys/net/ipv4/conf/bond0.3001/forwarding"
established = "vtysh -c 'show bgp ipv4 unicast summary json' | grep Established"
primary.succeed(f"echo 0 > {transit_forwarding}")
primary.succeed("ip link set bond0.3001 up")
primary.wait_until_succeeds(established)
assert not owns(primary, "bond0.20")
assert not owns(primary, "bond0.10", "10.1.1.1")
primary.succeed("ip route show 10.1.2.0/24 | grep 'dev bond0.20.*metric 100'")
primary.succeed("ip route show 10.1.1.0/24 | grep 'dev bond0.10.*metric 100'")
primary.succeed("ping -I 10.1.2.5 -c 1 -W 2 10.1.2.10")
primary.succeed("ping -I 10.1.1.5 -c 1 -W 2 10.1.1.6")
primary.succeed("systemctl restart frr")
primary.wait_for_unit("frr.service")
primary.wait_until_succeeds(established)
path("10.254.0.8")
primary.wait_until_succeeds("vtysh -c 'show bgp ipv4 unicast neighbors 10.254.0.1 advertised-routes json' >/tmp/advertised.json")
advertised = json.loads(primary.succeed("cat /tmp/advertised.json"))
assert "10.1.2.0/24" not in advertised.get("advertisedRoutes", {})
assert "10.1.1.0/24" not in advertised.get("advertisedRoutes", {})


# Roon discovery crosses between Trusted and ROON on UDP 9003 by broadcast and
# by the SOOD group, keeping the original source address and port, so ROCK's
# unicast replies are routed straight back to the client. The relay does not
# depend on which gateway holds Trusted's VRRP /24.
client.succeed("ip netns add roon; ip link add roon link eth1 type vlan id 60; ip link set roon netns roon; ip -n roon link set roon name peer")
client.succeed("ip -n roon link set lo up; ip -n roon link set peer up; ip -n roon addr add 10.1.4.10/24 dev peer; ip -n roon route add default via 10.1.4.1")
udp = "python /etc/gateway-udp.py"
for port in (9003, 9004):
    client.succeed(f"ip netns exec roon {udp} echo 0.0.0.0 {port} /tmp/rock-{port} 239.255.90.90 >/tmp/rock-{port}.log 2>&1 &")
    client.wait_until_succeeds(f"test -f /tmp/rock-{port}.ready")
client.succeed(f"{udp} echo 0.0.0.0 9003 /tmp/trusted-9003 >/tmp/trusted-9003.log 2>&1 &")
client.wait_until_succeeds("test -f /tmp/trusted-9003.ready")


def discovery(label):
    for sport, destination in ((45010, "10.1.2.255"), (45011, "255.255.255.255"), (45012, "239.255.90.90")):
        reply = client.wait_until_succeeds(f"{udp} request 10.1.2.10 {sport} {destination} 9003 {label}-{sport}", timeout=30)
        assert reply.strip() == f"reply-{label}-{sport} 10.1.4.10:9003", reply
        client.succeed(f"grep -x '{label}-{sport} 10.1.2.10' /tmp/rock-9003")
    client.succeed(f"ip netns exec roon {udp} send 10.1.4.10 45013 10.1.4.255 9003 {label}-announce")
    client.wait_until_succeeds(f"grep -x '{label}-announce 10.1.4.10' /tmp/trusted-9003")


assert not owns(primary, "bond0.20")
discovery("backup-vip")
assert not owns(primary, "bond0.20")

# The backup has no WAN, so the primary reclaims the VIPs as soon as it can route
# again, without a handback.
primary.succeed(f"echo 1 > {transit_forwarding}")
primary.wait_until_succeeds("ip -4 addr show dev bond0.20 | grep '10.1.2.1/24'", timeout=30)
primary.wait_until_succeeds("ip -4 addr show dev bond0.10 | grep '10.1.1.1/24'", timeout=10)
backup.wait_until_succeeds("! ip -4 addr show dev trusted | grep -q '10.1.2.1/24'", timeout=10)
backup.wait_until_succeeds("! ip -4 addr show dev servers | grep -q '10.1.1.1/24'", timeout=10)
path("10.254.0.0")

# A restarted backup does not take the VIPs back.
backup.succeed("systemctl restart keepalived")
backup.sleep(3)
assert not owns(backup, "trusted")
assert not owns(backup, "servers", "10.1.1.1")
discovery("primary-vip")
client.succeed(f"{udp} send 10.1.2.10 45014 10.1.2.255 9004 other-port")
client.sleep(1)
client.fail("grep other-port /tmp/rock-9004")

# IPv6-only attachments retain their production addresses and OTBR identity.
for namespace, vlan, address in (
    ("thread", 1100, "fd74:f571:d3bd:1060::2"),
    ("matter", 1101, "fd74:f571:d3bd:1061::2"),
    ("av", 40, "fd74:f571:d3bd:40::2"),
):
    client.succeed(f"ip netns add {namespace}; ip link add {namespace} link eth1 type vlan id {vlan}")
    if namespace == "thread":
        client.succeed("ip link set thread address 0a:92:17:bd:44:6e")
    client.succeed(f"ip link set {namespace} netns {namespace}; ip -n {namespace} link set {namespace} name peer")
    client.succeed(f"ip -n {namespace} link set lo up; ip -n {namespace} link set peer up")
    client.succeed(f"ip -n {namespace} -6 addr add {address}/64 dev peer nodad")
    gateway = address.rsplit("::", 1)[0] + "::1"
    client.succeed(f"ip -n {namespace} -6 route add default via {gateway}")
client.succeed("ip -n thread -6 addr add fd42:dfb5:24e4:1::2/128 dev lo nodad")
client.succeed("ip -n thread -6 addr replace fe80::892:17ff:febd:446e/64 dev peer nodad")
client.succeed("ip -n thread -6 addr add fe80::dead/64 dev peer nodad")

def advertise(namespace="thread", source="fe80::892:17ff:febd:446e", lifetime=120, mac=""):
    client.succeed(f"ip netns exec {namespace} python /etc/gateway-matter.py ra peer {source} {lifetime} {mac}")

# The access VLANs extend to the Kubernetes nodes by VXLAN. Each node reaches the
# gateway, devices on the physical VLAN and the other nodes as one segment.
client.succeed("ip -n av addr add 10.1.3.77/24 dev peer")
for vlan, prefix, physical in (
    (40, "fd74:f571:d3bd:40", "fd74:f571:d3bd:40::2"),
    (1100, "fd74:f571:d3bd:1060", "fd74:f571:d3bd:1060::2"),
    (1101, "fd74:f571:d3bd:1061", "fd74:f571:d3bd:1061::2"),
):
    for index, vtep in ((0, "10.254.1.1"), (1, "10.254.1.3")):
        pod = f"pod{vlan}n{index}"
        # udev would derive the same MAC for every link of this name.
        mac = f"02:00:00:{vlan // 100:02x}:{vlan % 100:02x}:0{index}"
        core.succeed(
            f"ip netns add {pod}; ip link add vx address {mac} type vxlan id {vlan}0{index} local {vtep} remote 10.254.254.1 dstport 4789; "
            f"ip link set vx netns {pod} name peer mtu 1500; ip -n {pod} link set peer up; "
            f"ip -n {pod} -6 addr add {prefix}::a{index}/64 dev peer nodad"
        )
        for target in (f"{prefix}::1", physical):
            core.wait_until_succeeds(f"ip netns exec {pod} ping -6 -c 1 -W 2 {target}", timeout=30)
    core.wait_until_succeeds(f"ip netns exec pod{vlan}n0 ping -6 -c 1 -W 2 {prefix}::a1", timeout=30)
core.succeed("ip -n pod40n0 addr add 10.1.3.78/24 dev peer")
for target in ("10.1.3.1", "10.1.3.77"):
    core.wait_until_succeeds(f"ip netns exec pod40n0 ping -c 1 -W 2 {target}", timeout=30)

# Only the nodes may use the tunnels: the same frames from another transit host are
# dropped. The gateway would answer the real node either way, so observe whether the
# sender's ARP request reached the AV device, as the node's did.
client.succeed("ip -n av neigh show 10.1.3.78 | grep -q lladdr")
core.succeed(
    # One host cannot hold two tunnels with the same VNI.
    "ip -n pod40n0 link delete peer; ip netns add forged; ip link add vx address 02:00:00:00:28:ff type vxlan id 4000 local 10.254.253.53 remote 10.254.254.1 dstport 4789; "
    "ip link set vx netns forged name peer; ip -n forged link set peer up; ip -n forged addr add 10.1.3.79/24 dev peer"
)
core.fail("ip netns exec forged ping -c 3 -W 2 10.1.3.77")
client.succeed("test -z \"$(ip -n av neigh show 10.1.3.79)\"")

# A forged RA cannot supply a route, even with the correct OTBR link-local address.
advertise(mac="0a:92:17:bd:44:6f")
primary.sleep(1)
primary.succeed("test -z \"$(ip -6 route show fd42:dfb5:24e4:1::/64)\"")
advertise(source="fe80::dead")
primary.sleep(1)
primary.succeed("test -z \"$(ip -6 route show fd42:dfb5:24e4:1::/64)\"")
advertise()
primary.wait_until_succeeds("ip -6 route show fd42:dfb5:24e4:1::/64 | grep 'via fe80::892:17ff:febd:446e dev br1100'")
primary.succeed("test -z \"$(ip -6 route show default)\"; test -z \"$(ip -6 route show fd00:dead::/64)\"; test -z \"$(ip -6 route show fd00:beef::/64)\"")
primary.succeed("test -z \"$(ip -6 route show fd42:dfb5:24e4::/48)\"")
primary.fail("ip -6 addr show dev br1100 | grep fd00:dead")
primary.succeed("test $(cat /sys/class/net/br1100/mtu) = 1500")

# Router advertisements on the old AV path never establish Thread routing.
advertise("av", mac="0a:92:17:bd:44:6e")
primary.succeed("ip -6 route show fd42:dfb5:24e4:1::/64 | grep br1100")
primary.fail("ip -6 route show fd42:dfb5:24e4:1::/64 | grep br40")

# UDP uses dynamically advertised Matter ports, scoped by endpoint and prefix.
for namespace, address in (
    ("thread", "fd42:dfb5:24e4:1::2"),
    ("thread", "fd74:f571:d3bd:1060::2"),
    ("matter", "fd74:f571:d3bd:1061::2"),
    ("av", "fd74:f571:d3bd:40::2"),
):
    client.succeed(f"ip netns exec {namespace} python /etc/gateway-matter.py serve {address} >/tmp/{namespace}-udp.log 2>&1 &")
client.succeed("python /etc/gateway-matter.py serve fd74:f571:d3bd:20::10 >/tmp/trusted-udp.log 2>&1 &")
for source, destination in (
    ("matter", "fd42:dfb5:24e4:1::2"),
    ("thread", "fd74:f571:d3bd:1061::2"),
    ("matter", "fd74:f571:d3bd:40::2"),
    ("av", "fd74:f571:d3bd:1061::2"),
    ("thread", "fd74:f571:d3bd:20::10"),
):
    bind = " fd42:dfb5:24e4:1::2" if source == "thread" else ""
    client.wait_until_succeeds(f"ip netns exec {source} python /etc/gateway-matter.py probe {destination}{bind}")
client.succeed("python /etc/gateway-matter.py probe fd42:dfb5:24e4:1::2")
client.succeed("python /etc/gateway-matter.py probe fd74:f571:d3bd:1060::2")
client.succeed("python /etc/gateway-matter.py probe fd74:f571:d3bd:1061::2")
client.fail("ip netns exec av python /etc/gateway-matter.py probe fd42:dfb5:24e4:1::2")
client.fail("ip netns exec matter python /etc/gateway-matter.py probe fd74:f571:d3bd:1060::2")
client.succeed("ip -n matter -6 addr add fd74:f571:d3bd:1061::3/64 dev peer nodad")
client.fail("ip netns exec matter python /etc/gateway-matter.py probe fd42:dfb5:24e4:1::2 fd74:f571:d3bd:1061::3")
# Only the Matter controller reads the OTBR diagnostics, and only on their port.
for port in (8081, 8082):
    client.succeed(f"ip netns exec thread python -m http.server {port} --bind fd74:f571:d3bd:1060::2 >/tmp/otbr-{port}.log 2>&1 &")
    client.wait_until_succeeds(f"ip netns exec thread curl -gfsS --max-time 2 http://[fd74:f571:d3bd:1060::2]:{port}")
otbr = "ip netns exec matter curl -gfsS --max-time 2 --interface fd74:f571:d3bd:1061::{} http://[fd74:f571:d3bd:1060::2]:{}"
client.succeed(otbr.format(2, 8081))
client.fail(otbr.format(3, 8081))
client.fail(otbr.format(2, 8082))
client.fail("curl -gfsS --max-time 2 http://[fd74:f571:d3bd:1060::2]:8081")

# Route lifetime and removal belong to RA processing, without a static fallback.
advertise(lifetime=0)
primary.wait_until_succeeds("test -z \"$(ip -6 route show fd42:dfb5:24e4:1::/64)\"")
advertise()
primary.wait_until_succeeds("ip -6 route show fd42:dfb5:24e4:1::/64 | grep br1100")
primary.succeed("networkctl reconfigure br1100")
advertise()
primary.wait_until_succeeds("ip -6 route show fd42:dfb5:24e4:1::/64 | grep br1100")

primary.wait_for_unit("discovery-reflector.service")
matter = "python /etc/gateway-matter.py"
for namespace in ("thread", "matter", "av"):
    client.succeed(f"ip netns exec {namespace} python /etc/gateway-matter.py mdns-listen peer /tmp/{namespace}-mdns >/tmp/{namespace}-mdns.log 2>&1 &")
    client.wait_until_succeeds(f"test -e /tmp/{namespace}-mdns")
client.succeed("python /etc/gateway-matter.py mdns-announce trusted _meshcop._udp.local")
for namespace in ("thread", "matter", "av"):
    client.wait_until_succeeds(f"grep -q meshcop /tmp/{namespace}-mdns")
client.succeed("python /etc/gateway-matter.py mdns-announce trusted _unlisted._tcp.local")
client.sleep(2)
for namespace in ("thread", "matter", "av"):
    client.fail(f"grep -q unlisted /tmp/{namespace}-mdns")

# Apple Home and AirPlay services cross only from AV devices to Trusted clients.
client.succeed(f"{matter} mdns-listen trusted /tmp/trusted-mdns >/tmp/trusted-mdns.log 2>&1 &")
client.wait_until_succeeds("test -e /tmp/trusted-mdns")
client.succeed(f"ip netns exec av {matter} mdns-announce peer _airplay._tcp.local")
client.wait_until_succeeds("grep -q _airplay /tmp/trusted-mdns")
client.succeed(f"{matter} mdns-announce trusted _hap._tcp.local")
client.sleep(2)
client.fail("grep -q _hap /tmp/av-mdns")

# ROON reflects over IPv4, and only the BluOS controller service reaches
# Trusted: the players' AirPlay advertisements stay on ROON.
client.succeed(f"{matter} mdns-listen trusted /tmp/trusted-mdns4 ipv4 >/tmp/trusted-mdns4.log 2>&1 &")
client.wait_until_succeeds("test -e /tmp/trusted-mdns4")
client.succeed(f"ip netns exec roon {matter} mdns-announce peer _airplay._tcp.local ipv4")
client.succeed(f"ip netns exec roon {matter} mdns-announce peer _musc._tcp.local ipv4")
client.wait_until_succeeds("grep -q _musc /tmp/trusted-mdns4")
client.sleep(1)
client.fail("grep -q _airplay /tmp/trusted-mdns4")
primary.succeed("systemctl restart discovery-reflector; networkctl reload")
primary.wait_for_unit("discovery-reflector.service")
primary.fail("journalctl -b -u systemd-networkd -u frr --no-pager | grep -E 'Unknown (key|section|command)|Failed to parse|Invalid configuration'")

# The test's virtual switch drops frames over 1500 bytes, so full-size access frames
# are checked last, with a node behind a local link in place of the transit VLAN.
primary.succeed("test $(cat /sys/class/net/bond0.3001/mtu) -ge 1550")
# networkd would recreate the VLAN, and units that want networkd would start it again.
primary.succeed("systemctl mask --runtime systemd-networkd.service")
primary.execute("systemctl stop 'systemd-networkd*.socket' systemd-networkd.service")
primary.wait_until_fails("systemctl is-active systemd-networkd.service", timeout=30)
primary.succeed(
    "ip link delete bond0.3001; ip netns add node; "
    "ip link add bond0.3001 mtu 9000 type veth peer name transit mtu 9000 netns node; "
    "ip link set bond0.3001 up; ip addr add 10.254.0.0/31 dev bond0.3001; ip -n node link set lo up; ip -n node link set transit up; "
    "ip -n node addr add 10.254.0.1/31 dev transit; ip -n node addr add 10.254.1.1/32 dev lo; "
    "ip -n node route add 10.254.254.1 via 10.254.0.0; "
    "ip -n node link add pod address 02:00:00:00:28:00 mtu 1500 type vxlan id 4000 local 10.254.1.1 remote 10.254.254.1 dstport 4789; "
    "ip -n node link set pod up; ip -n node -6 addr add fd74:f571:d3bd:40::a0/64 dev pod nodad"
)
primary.succeed("ip route replace 10.254.1.1/32 via 10.254.0.1")
primary.wait_until_succeeds("ip netns exec node ping -6 -c 1 -W 2 fd74:f571:d3bd:40::1", timeout=30)
primary.succeed("ip netns exec node ping -6 -M do -s 1452 -c 1 -W 2 fd74:f571:d3bd:40::1")
