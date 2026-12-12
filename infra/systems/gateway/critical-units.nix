# The daemons the gateway needs to route, hold its VIPs, serve DHCP and stay
# administrable.
[
  "systemd-networkd"
  "keepalived"
  "frr"
  "kea-dhcp4-server"
  "sshd"
]
