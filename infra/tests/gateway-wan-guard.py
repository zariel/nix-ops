isp.start()
lan.start()
isp.wait_for_unit("multi-user.target")

# The capture starts before the gateway boots, so every frame wan0 sends is recorded.
isp.succeed("tcpdump -U -i eth1 -n -w /tmp/wan.pcap >/dev/null 2>&1 &")
isp.wait_until_succeeds("test -s /tmp/wan.pcap")

gateway.start()
gateway.wait_for_unit("sshd.service")
gateway.wait_until_succeeds("systemctl is-active systemd-networkd.service")
gateway.wait_until_succeeds("ip link show wan0")
# A design that raises wan0 without the guard would do so within this window.
gateway.sleep(30)

flags = gateway.succeed("ip -o link show wan0").split("<")[1].split(">")[0].split(",")
assert "UP" not in flags and "LOWER_UP" not in flags, flags
gateway.fail("systemctl is-active gateway-wan.service")
gateway.fail("systemctl is-active gateway-guard.service")
gateway.succeed("systemctl is-active systemd-networkd.service")
gateway.fail("ip -4 addr show dev wan0 | grep -F 198.18.0.")

mac = gateway.succeed("cat /sys/class/net/wan0/address").strip()
isp_mac = isp.succeed("cat /sys/class/net/eth1/address").strip()
# A transmitted multicast frame from isp proves the capture records traffic, so
# that zero frames from wan0 is evidence rather than an empty capture.
isp.succeed("ping -6 -c 1 -I eth1 ff02::1 >/dev/null 2>&1 || true")
isp.succeed("pkill tcpdump")
isp.sleep(1)


def frames(source):
    return int(isp.succeed(f"tcpdump -r /tmp/wan.pcap -n -e ether src {source} 2>/dev/null | wc -l").strip())


# Any frame from wan0 would mean the link came up without a loaded guard.
assert frames(isp_mac) > 0, "capture recorded no frames from isp"
assert frames(mac) == 0, mac

add_trusted_client(lan)
administrable(lan)
gateway.wait_for_unit("multi-user.target")

# Repair only the guard. A dependency failure would leave WAN inactive
# indefinitely, even after the guard's own retry succeeds.
networkd = invocation_ids(gateway, ["systemd-networkd.service"])
gateway.succeed("touch /run/allow-guard")
gateway.wait_until_succeeds("systemctl is-active gateway-guard.service", timeout=30)
gateway.wait_until_succeeds("ip -4 route show default | grep 'via 198.18.0.1 dev wan0'", timeout=60)
gateway.succeed("systemctl is-active gateway-wan.service")
gateway.wait_until_succeeds("systemctl is-active link-configured@wan0.service", timeout=30)
assert invocation_ids(gateway, ["systemd-networkd.service"]) == networkd
assert_no_hot_restarts(gateway)
