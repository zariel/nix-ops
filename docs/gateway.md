# Gateway migration

`nixosConfigurations.gateway` tracks `../vyos-config` through `82b8925b`.
On 2027-01-02 all 51 live VyOS DHCP reservations matched the NixOS
configuration by subnet, name, MAC and IPv4 address. The three WireGuard
peer routes, both DDNS names and the four BGP neighbour addresses also matched.
The live configuration takes precedence when preparing cutover.
No installation or activation is performed by adding this host.

The gateway is developed on `main`; the earlier `nixos-gateway` branch is merged
and no longer used. Use `jj status` and `jj log -r '@ | main'` to confirm a
workspace's base before building.

The NixOS replacement retains VyOS's VRRP identities for Trusted and Servers.
Trusted keeps permanent `10.1.2.5/32`, floating `10.1.2.1/24`, backup peer
`10.1.2.6` and VRID 20. Servers keeps permanent `10.1.1.5/32`, floating
`10.1.1.1/24`, backup peer `10.1.1.6` and VRID 10. Both run at priority 200 and
preempt the standby as soon as the primary can route, because
trusted-backup has no WAN. The two instances form the keepalived sync group
`GATEWAY`, so the VIPs always move together and conntrack never sees one
direction of a flow through each gateway. FRR originates each /24 only while
its VIP is present. Stop VyOS before starting the NixOS primary on the shared
network. The two gateways share router addresses and the NixOS VLANs skip
IPv6 duplicate address detection, so shut VyOS down fully before booting NixOS.

Keepalived holds a VIP only while the gateway can route. Both VRRP instances track
`gateway_can_route`. It checks the kernel's `policy_loaded` counter and forwarding
state, carrier and configuration on `bond0.3001`, and the BGP session to the
core. Its `init_fail` setting keeps a newly started instance in FAULT until the
script has passed, so a gateway that cannot route hands both VIPs to the backup.
WAN state is not a condition, because the backup has no WAN either.

## Ownership and maintenance

- systemd-networkd owns physical links, the LACP bond, VLANs, WireGuard, WAN DHCP,
  IPv6 advertisements, and the dedicated service addresses on loopback.
  Networkd configures links independently of application readiness.
- FRR owns BGP, PIM/IGMP/MLD and the static reject route. Networkd learns the Thread
  OMR route from OTBR and leaves foreign routes, nexthops and policy rules alone. There is no OSPF in
  the live configuration, so none is enabled here.
- nftables owns filtering, NAT, MSS adjustment and the TFTP conntrack helper.
  Its dedicated `inet gateway` table is replaced atomically; other tables and
  conntrack state are not flushed.
- WireGuard clients use `vpn.cbannister.casa:51820`. Public DNS aliases it to
  `ipv4.cbannister.casa` in Cloudflare. Internally, dns1 hosts the dynamic VPN
  zone and replicates it to dns2 and dns3. Every five minutes ddclient checks
  wan0 for IPv4 changes and updates Cloudflare and dns1 separately. The API
  token is in `secrets/gateway-cloudflare.yaml` and the scoped TSIG key in
  `secrets/vpn-ddns.yaml`.
- Kea supplies DHCPv4 with persistent memfile leases. Atftpd supplies TFTP.
  Kea D2 updates lease records in the gateway's BIND primary. The three DNS VMs
  serve persistent secondary copies through the DNS VIP.
  Reservations are ordinary Nix entries
  in `infra/systems/gateway/reservations.nix`, grouped by subnet: `name = [ "MAC" "IP" ];`.
  All 53 live reservations are included, including MACs used in different VLANs.
- Chrony, node-exporter, FRR, Matchbox 0.11.0 and the discovery reflector run
  as native systemd services. There are no application containers on this
  gateway. UniFi OS Server runs separately on pve2 VM 203 at `10.1.0.23`.
- Networkd owns the application's `/32` addresses on loopback and an unreachable
  summary route for `10.5.0.0/26`. FRR announces that host block through the ICX.
  Application restarts and removal of one address do not withdraw other services;
  removal of the summary route withdraws the block.
- Matchbox serves only `10.5.0.8:80`, as the unprivileged `matchbox` user.
  Its private mount namespace exposes the boot data read-only. The firewall
  allows HTTP from trusted, servers, management and AV, and permits only
  tracked replies from the service identity. Guest and WAN requests are denied.

Kea is configured through `services.kea.dhcp4.settings`; NixOS generates its
JSON configuration and manages the service and state directory. Reservations
remain scoped to their subnet, and client classes select PXE boot files and
UniFi discovery options. No SQL database or HTTP control API is enabled.
`services.atftpd` serves the boot assets from `/var/lib/tftpboot`.

## Startup and readiness

Choose the smallest prerequisite for a new service. The three local targets
can become ready independently. None waits for WAN, DNS, BGP or LAN carrier.

| Unit | What it establishes | Consumers |
| --- | --- | --- |
| `network-pre.target` | The guard, packet filter and cached Spamhaus rules have finished their initial load attempts. Raising wan0 also requires a successful guard. | networkd |
| `gateway-addresses-ready.target` | networkd has configured the service addresses on lo. | BIND, Kea D2, chronyd, node exporter, Matchbox and TFTP |
| `gateway-dhcp-links-ready.target` | networkd has configured Kea's listening interfaces and subnet links. | Kea DHCPv4 |
| `gateway-vrrp-links-ready.target` | networkd has configured the VRRP interfaces and the links keepalived tracks. | keepalived |
| `boot-complete.target` | The local targets, critical daemons, firewall policy and forwarding passed the boot check. | systemd boot counting |

`lifecycle.nix` derives the link sets from Kea and keepalived. Each local
target follows its `link-configured@INTERFACE.service` instances. Removing
a device drops the affected targets. Recreating it starts the link check
again and pulls those targets back in. Kea also reloads to reopen its
packet socket on the new interface index. Restarting networkd alone
leaves the checks and consumers running.

### Choosing dependencies

Use `after` when both services start independently. It orders their jobs
when both are queued. For example, Kea starts after D2 and D2 after BIND.
Restarting DHCP leaves a stopped D2 alone, and leases still work without
DNS updates. Both FRR and keepalived start after nftables, which owns its
own retries.

Add `wants` when starting the consumer should also request the prerequisite.
A listener requests the address target so a manual start also runs any
outstanding link checks. A failed check still lets the listener attempt
its bind, so it needs a retry policy. Later link loss leaves it running.

```nix
systemd.services.example = {
  wants = [ "gateway-addresses-ready.target" ];
  after = [ "gateway-addresses-ready.target" ];
};
```

Use `wantedBy`, `bindsTo` and `after` on the device when a service must
start on appearance and stop on removal. CAKE, the discovery reflector
and netconsole follow their devices. Netconsole also requests the configfs
mount and retries until the kernel exposes its configuration directory.
FRR follows address changes itself. SSH starts independently of the LAN.

The static VLANs use `ConfigureWithoutCarrier` and skip duplicate address
detection for static IPv6 addresses. This lets Kea and keepalived start
while the bond waits for its switch. Kea retries socket opens. Eligibility
to hold the VIPs additionally requires firewall policy, forwarding and an
established BGP session to the core.

### WAN and DNS

The initrd normally renames wan0 before stage 2 sees it. Networkd startup
therefore triggers `gateway-wan.service` for a NIC already present at boot.
The device triggers it on hotplug.

Networkd leaves wan0 down until `gateway-wan.service` runs `networkctl up wan0`.
The service starts after the guard and checks that the guard is active in
`ExecStartPre`. A failed check retries every two seconds. Using `Requires=`
here would cancel the start job on guard failure before the retry policy
could take effect.

WAN bring-up requests `link-configured@wan0.service`, which waits for
networkd to report a routable link. The gateway can reach
`network-online.target` before a lease arrives. A carrier loss shorter
than three seconds leaves the lease alone.

Start WAN jobs from timers so an outage cannot delay local boot. Use
`requires` and `after` on the appropriate oneshot. These checks run again
on each activation because a previous lease or DNS answer can expire.

- `gateway-wan-ready.service` waits for the wan0 link check and a current
  IPv4 default route on wan0. DDNS can update the internal VPN record even
  when public DNS is unavailable.
- `gateway-dns-ready@HOST.service` waits for WAN readiness, an IPv4 answer
  for HOST and a current WAN route when the lookup returns. Spamhaus waits
  for `www.spamhaus.org` before consuming a download attempt.

The gateway resolves its own queries through systemd-resolved using `1.1.1.1`
and ignores DNS servers offered by the ISP. Clients use the internal DNS VIP.

### Diagnosing a wait

Start with the pending jobs, then inspect the relevant target and the
individual interface. These commands trace a DHCP startup delay on VLAN 30.

```sh
systemctl list-jobs
systemctl list-dependencies gateway-dhcp-links-ready.target
systemctl status link-configured@bond0.30.service
networkctl status bond0.30
journalctl -b -u gateway-boot-ready.service
```

For a WAN outage, check the guard, administrative state and lease in order.

```sh
journalctl -b -u gateway-guard -u gateway-wan -u link-configured@wan0
networkctl status wan0
ip -4 route show default dev wan0
```

`gateway-boot-ready.service` logs the blocking prerequisite when it changes.
It checks the local targets, daemons in `critical-units.nix` and
`/etc/keepalived/gateway-routing-state` every two seconds for up to ten
minutes. It also rejects keepalived script execution errors in the boot
journal. This keeps the first `boot-complete.target` job pending while
services retry.

`gateway-lifecycle-lint` is an evaluation-time check, and its assertions fail the build.
Units must not use `Requires=`, `BindsTo=`, `PartOf=`, `Requisite=` or `Upholds=`
on systemd-networkd, sops-install-secrets, gateway-guard or nftables. No unit
may reference `systemd-networkd-wait-online@`, bring a link down or disable
forwarding in its stop commands. Keepalived must read its configuration from
`/etc/keepalived/keepalived.conf`. The critical daemons, nftables, the guard,
WAN bring-up and the secrets installer must have a restart policy and no
start limit. Both nftables and the guard must request `network-pre.target`
and start before it.

The secrets installer starts at sysinit and retries decryption with backoff.
Networkd, BIND, D2 and ddclient order after that initial attempt. The lint
checks that these units have no start limit. Networkd can configure the
other interfaces while the key is missing. If networkd skipped wg01,
successful secret installation queues a reload to create it.

Both VRRP peers read `/etc/keepalived/keepalived.conf`, so a SIGHUP reload
applies a configuration-only change. On the primary, a unit or package
change restarts keepalived once after activation. `gateway-vrrp-reclaim`
then checks that a routing-capable primary holds both VIPs. The reclaim and
boot checks read the same script error patterns from
`/etc/keepalived/script-error-patterns`. A disabled track script blocks those
checks. The primary's keepalived package also counts a script that fails to
execute as a failed check at runtime.

## Host service addresses

The site host-service policy, kept in the infra workspace as
`docs/host-services.md`, reserves `10.5.0.0/16` for host-owned services, with one `/26` per host.
NetBox holds the gateway's reserved `10.5.0.0/26` block. The settings in
`roles/gateway-services/settings.nix` feed listeners, DHCP options, DNS records
and firewall destinations. The BGP `network` statement advertises this `/26`;
the entire `/16` is not originated. Unallocated addresses in the block hit its
unreachable route instead of following the WAN default.

| Service | Dedicated address | DNS name |
| --- | --- | --- |
| Matchbox | `10.5.0.8` | `matchbox.cbannister.casa` |
| TFTP | `10.5.0.9` | `gateway-tftp.cbannister.casa` |
| NTP | `10.5.0.10` | `gateway-ntp.cbannister.casa` |
| Node exporter | `10.5.0.11` | `gateway-metrics.cbannister.casa` |
| DHCP DNS primary | `10.5.0.53` | `gateway-dhcp-dns.cbannister.casa` |

Router identity `10.254.254.1`, the core BGP link `10.254.0.0/31`, SSH/SFTP
management access and the Trusted and Servers VRRP identities keep their existing addresses. DHCP broadcast,
mDNS and the WireGuard WAN listener retain their protocol-specific attachments.
The shared resolver VIP `10.254.253.53` stays on the independent DNS hosts.

Changes are staged across `../vyos-config`, this gateway branch and `../home-ops`.
VyOS gains compatibility listeners before clients switch; its container bridge
and BGP announcement shrink to `/26`. NixOS serves only the dedicated endpoints.
VyOS NAT rule 305, which redirected NTP sent to `10.254.254.1` from transit,
has no counterpart: its last client, the NAS, takes time from Beefchunk's
loopback `10.254.254.10` since 2026-11-29.
Deploy the new service DNS records before updating the metrics target, and migrate
NTP/PXE clients before cutover. The canonical policy documents ordering, rollback,
NetBox activation and the legacy `/24` hold. The service-address migration was
rolled out on VyOS on 2026-11-14, together with the three DNS VMs, Kubernetes
NTP/metrics consumers and Beefchunk's NTP client. VyOS advertises the `/26` and
retains compatibility endpoints; NetBox reflects the verified live addresses.
The native NixOS gateway, its systemd hardening and DHCP DNS primary still require
the separate OS installation and cutover described below.

## Service isolation and resource limits

`infra/systems/gateway/hardening.nix` supplements the pinned NixOS and systemd unit
defaults. `sandbox.nix` defines the common restrictions for gateway-owned units:
no privilege escalation, read-only system files, private temporary files and
devices, blocked namespace creation, syscall filtering and native-only syscall
architecture. Network daemons cannot access host management sockets or raw SOPS
secrets. Each unit receives only its required address families and capabilities.
Systemd delivers BIND and D2 credentials separately.

| Service | Required access and exceptions | Hard memory limit |
| --- | --- | --- |
| FRR | Network administration, raw sockets and privilege dropping; writes `/run/frr` and managed persistent PIM state in `/var/lib/frr`. The pinned Zebra binary requests `CAP_SYS_ADMIN`, while mount and namespace operations remain blocked. | 1 GiB |
| Keepalived | VRRP network administration and raw sockets. The native module's PID files require writable `/run`. | 256 MiB |
| Kea DHCPv4 | IPv4 packet sockets and its managed lease/runtime directories. | 512 MiB |
| Kea D2 | No capabilities; IP traffic restricted to localhost. | 256 MiB |
| BIND | Existing upstream sandbox; IP traffic restricted to localhost and the three DNS replicas. | 1 GiB |
| TFTP | Dynamic unprivileged user, privileged-port binding, read-only boot files. Upload requests are rejected. | 128 MiB |
| Syslog forwarding | Dynamic unprivileged user; reads the journal with a persistent cursor, writes managed state/runtime directories and connects only to `10.45.0.2`. | 256 MiB |
| Matchbox | Dedicated unprivileged user; binds only IPv4 TCP 80 and reads boot assets. | 256 MiB |
| Chrony | Retains clock adjustment; no direct hardware clock devices. | 128 MiB |
| Discovery reflector | Dynamic unprivileged user with raw packet access; binds no IP port and has no IP traffic on its sockets. | 128 MiB |
| Node exporter | Existing upstream sandbox and no capabilities. Read-only timex syscalls remain available for metrics. | 512 MiB |
| D-Bus broker / NSS cache | Local IPC and identity lookup, with capability/syscall restrictions. | 256 / 128 MiB |
| SSH | Retains host filesystem access and privilege transitions for sudo and deployment. | 1 GiB |
| Nix daemon | Retains build namespaces and privilege transitions; only root and chris may submit requests. | 2 GiB |

Soft memory thresholds precede the hard limits. A process exceeding its hard
limit can be killed; restart policies recover network daemons after failures.
These limits leave headroom for the configured home network, and must be reviewed
if route counts, lease counts or enabled workloads grow substantially. Routing
services have no CPU quota. Matchbox is limited to one CPU, and Nix builds use
one job/one core with lower CPU and I/O weights.

Other boot and hardware services retain their upstream unit restrictions. The
manager defaults to 512 tasks per unit and disables core dumps; units can retain
explicit limits where their function requires them. Coredump storage and processing
are disabled, and journald storage is bounded to 256 MiB on disk and 64 MiB at
runtime. SSH, Nix, activation and secret installation remain privileged host
administration boundaries. These restrictions reduce the impact of a compromised
service; they do not isolate the host kernel from its routing daemons.

The `gateway-hardening` VM check boots the complete production service set with
test hardware and credentials. It exercises WAN DHCP, client leases, TFTP reads
and denied writes, live syslog forwarding, SSH/sudo, sandboxed Nix builds, service
recovery and asset uploads. Process identities, mount restrictions and cgroup
limits are observed through the kernel. The other gateway checks cover BGP,
VRRP, DNS replication, packet filtering, mDNS reflection, Roon discovery relaying
and feed-update failure recovery.

### Upload Matchbox assets

The `chris` account belongs to `matchbox-assets`. Upload files to the writable
host directory; the running service sees the same files through a read-only
mount at `/var/lib/matchbox`:

```sh
scp new-image.img chris@10.1.2.5:/var/lib/gateway/matchbox/assets/
curl http://10.5.0.8/assets/new-image.img
```

No service restart is needed. Keep uploaded files readable by the service, for
example mode `0644`. During the initial data import, run these commands as root so existing files can
also be replaced over SFTP:

```sh
chgrp -R matchbox-assets /var/lib/gateway/matchbox/assets
chmod -R g+rwX /var/lib/gateway/matchbox/assets
```

The service user is not a member of the upload group.

References: [systemd execution restrictions](https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html),
[systemd resource controls](https://www.freedesktop.org/software/systemd/man/latest/systemd.resource-control.html),
[FRR Zebra capability requirements](https://github.com/FRRouting/frr/blob/frr-10.7.1/zebra/main.c).

## DHCP DNS

The gateway is the writable primary for `dhcp.cbannister.casa` and the reverse
zones of its six DHCPv4 networks. Kea D2 submits authenticated updates over
loopback. Each DNS VM transfers these zones from `10.5.0.53` and answers
queries from its local persistent copy. DHCP advertises `10.254.253.53`;
direct access to `172.53.53.53` remains permitted during migration.
Static `cbannister.casa` and `unifi` forward zones remain managed independently
on each DNS VM.

Lease names use `<hostname>.<network>.dhcp.cbannister.casa`. Reservation names
take precedence over names supplied by those clients. Unnamed dynamic clients
receive names such as `host-10-1-2-200.trusted.dhcp.cbannister.casa`. The network
suffix keeps names separate when a device uses more than one VLAN. Kea accepts
client-supplied names, but D2 can write forward records only in the DHCP zone.
Kea updates A and PTR records on acquisition and renewal, and removes them on
release or lease reclamation.

There are no hardcoded PTR records. A reservation gets a PTR when it obtains a
lease; an offline reservation or a device configured with a static address does
not get a PTR from this mechanism. The obsolete `10.1.8.0/24` reverse zone is
removed. SLAAC and Thread addresses are outside this DHCPv4 integration.
ROON's static reverse zone is also replaced by the replicated DHCP zone. The Roon
devices keep their static `cbannister.casa` A records, such as
`rock.cbannister.casa`, while their PTRs name lease records such as
`rock.roon.dhcp.cbannister.casa`.

The primary sends zone notifications to all three DNS VMs. A gateway outage
stops changes, but existing secondary copies remain authoritative for up to
30 days without a successful refresh. Each VM can restart and use its saved
copy during that interval. A freshly installed VM needs an initial transfer
before it can answer lease queries. DHCP DNS availability does not control VIP
health or DHCP service startup.

The TSIG secret is encrypted in `secrets/gateway-ddns.yaml` for the gateway and
administrator age recipients. Sops-nix decrypts it to the root-only
`/run/secrets/gateway-ddns` before BIND and D2 start; systemd credentials deliver
it to both services. Changing the secret restarts both consumers. Only the three
DNS VM addresses can query or transfer zones from the gateway's network listener.
The update key can change A/DHCID records in the DHCP forward zone and PTR/DHCID
records in the reverse zones, but cannot change zone authority.

Preserve `/var/lib/bind` on all four machines, `/var/lib/kea` on the gateway,
and the gateway's SSH host identity used for SOPS decryption across reinstalls.
Retain the encrypted secret files and access to the administrator decryption
identity. Initial zone files are seeded only when absent; ordinary deployment
and restarts retain live data and journals. Serials are Unix times, as on VyOS,
both in the seeds and after each update, because the DNS VMs ignore a zone whose
serial is behind their copy.

To rotate the TSIG secret, edit `secrets/gateway-ddns.yaml` with SOPS and deploy
the gateway. Store a base64-encoded 32-byte random value under `tsig_secret`.
No DNS VM secret changes are required. The runtime-generated
`/run/named/kea-ddns.key` is recreated from the systemd credential at each BIND
start and is not a separate source of truth.

The DNS VMs already replicate from the VyOS primary at `10.5.0.53`. NixOS takes
over that address, so the VMs need no deployment at cutover. A fresh primary
seeds empty DHCP zones. Importing leases into Kea alone leaves those records
absent until clients renew. Renew a lease and verify its records through each
VM before relying on the VIP.

```sh
dig @10.254.53.0 -x 10.1.2.10
dig @10.254.53.2 -x 10.1.2.10
dig @10.254.53.4 -x 10.1.2.10
dig @10.254.253.53 chris-iphone.trusted.dhcp.cbannister.casa A
```

Use `journalctl -u kea-dhcp-ddns-server -u bind` on the gateway to inspect
updates, and `journalctl -u bind` on a DNS VM to inspect transfers. The
`checks.x86_64-linux.dhcp-dns` VM test covers real leases, replication, record
removal, primary recovery and a DNS VM reboot while the primary is unavailable.

Networkd fits a router whose physical topology changes infrequently. NetworkManager
connection profiles are an alternative when frequent interactive link changes
matter; a custom reconciler would add lifecycle and rollback behaviour to maintain.
Neither alternative eliminates a link interruption when recreating a bond or VLAN.

## Discovery reflection

The `discovery-reflector` unit runs netflector 0.17.1, packaged in
`packages/netflector`, for both mDNS and Roon discovery. Its configuration is
generated in `infra/systems/gateway/services.nix`; the build rejects one that
`netflector --check-config` refuses, such as two entries that could reflect the
same packet. netflector captures and re-emits through packet sockets, which
bypass nftables, so the firewall holds no mDNS or Roon discovery allowances; the
policy lives in the reflector configuration. Routed unicast replies are
filtered normally. The unit starts once the VLAN interfaces exist; netflector
then follows address changes itself, without ordering against networkd or VRRP.
It runs on the primary only; the trusted backup runs no reflector.

### mDNS

VyOS reflects mDNS through one Avahi process whose allow-list applies to every
reflector interface, so a VLAN that joins the reflector sends and receives every
listed service. The NixOS gateway instead grants each service between specific
VLAN pairs. Each grant names client VLANs, device VLANs and services: queries
cross from clients to devices, and the devices' answers and announcements cross
back. Nothing is reflected in the other direction.

| Services | Clients | Devices | Purpose |
| --- | --- | --- | --- |
| `_hap._tcp`, `_hap._udp`, `_airplay._tcp`, `_raop._tcp`, `_ipp._tcp`, `_printer._tcp`, `_companion-link._tcp` | Trusted | AV | Apple Home hubs, iPhones and Macs on Trusted control HomeKit accessories and AirPlay receivers on AV. AV may open only AirPlay return connections to Trusted, so it has no use for Trusted's services. |
| `_meshcop._udp`, `_matter._tcp`, `_matterc._udp`, `_matterd._udp` | Trusted, AV, OTBR, Matter controllers | the same VLANs | Thread border routers, Matter controllers and devices discover each other in every direction, as before. |
| `_musc._tcp` | Trusted | ROON | The BluOS app on Trusted finds the Bluesound players. Their Spotify, TIDAL, Qobuz Connect and AirPlay advertisements stay on ROON. |

Re-emitted mDNS is sourced from the gateway's own address on the egress VLAN
with hop limit 255, so clients accept the answers as on-link. Answers lose
link-local address records, which the other VLAN could not reach. The gateway's
IGMP and MLD memberships for the mDNS groups use the existing multicast
membership rules. Legacy unicast queriers, which ask from ephemeral ports, are
not served.

### Roon discovery

Roon discovery (SOOD) uses UDP 9003 broadcasts and the `239.255.90.90` group,
which do not cross VLANs. The `roon-discovery` entry relays both in each
direction between Trusted and ROON, unchanged: the source address, port and TTL
are kept, so ROCK and Trusted clients answer each other by routed unicast, which
the ROON firewall rules permit. A broadcast is recognised by its broadcast
frame, not by the interface's subnets, so the relay does not depend on
Trusted's VRRP `10.1.2.1/24`. It keeps working while the backup holds that
address, and it needs none of VyOS's start-up wait for it. A directed broadcast
is re-sent to the egress VLAN's directed broadcast, or to the limited broadcast
when the egress's first IPv4 address is a host route, as Trusted's `10.1.2.5/32`
is; a client listening on the port receives either.

## Firewall maintenance

Edit `infra/systems/gateway/firewall-policy.nix` for zones, named address/port sets,
and zone-to-zone permissions. `local` means the gateway itself. Entries such as
`ipv4.trusted.to.local` permit traffic from trusted clients to the gateway.
The policy imports `addressSet`, `portSet` and `setRef` from
`firewall-helpers.nix`. `addressSet [ "192.0.2.1" "192.0.2.2" ]` constructs an
IPv4 address set; `portSet [ 22 443 ]` constructs a port set. Both supply the
nftables type and interval flag, and return ordinary attribute sets.

Each zone-pair entry is an ordered list of rule attribute sets. The `tcp`,
`udp`, `tcpUdp` and `icmpv6` helpers set `l4proto` and preserve the other fields.
They reject an explicit `l4proto` in their argument. For example, this rule
allows SSH:

```nix
tcp {
  dport = 22;
  comment = "SSH";
}
```

Rules support `l4proto`, `saddr`, `daddr`, `sport`, `dport`, `icmpType`,
`icmpv6Type`, `limit`, `verdict` and `comment`. The verdict defaults to `accept`; use `verdict = "drop"`
for ordered exclusions. Match values can be single values or lists. Use
`setRef "k8s_nodes"` for a named set, `{ from = 30000; to = 65535; }` for a
port range, and `{ mask = "::ffff:ffff:ffff:ffff"; value = "::7c7d:c6ff:fec7:26ac"; }`
for a masked address match. Port matches require TCP or UDP. Unknown fields
and invalid port values fail evaluation. `limit = { rate = "10/second"; burst = 20; }`
limits a rule to that packet rate; packets beyond it fall through to later rules.

Address matches use the entry's IPv4 or IPv6 family. Shared DHCP, DNS, NTP,
SSH and TFTP rules are defined at the top of the policy file. Use
`comment` to describe the service or purpose.

IPv4 pings follow zone trust, as in VyOS's ping policy. `pingTargets` lists
the zones each zone may ping: the gateway every zone, Trusted every internal
zone, management, transit and servers the zones they operate, and guest, AV
and ROON only the gateway. Each permitted pair gets one echo-request rule ahead
of its other rules, created if the pair has none; new pings to the gateway are
limited to 10/second with a burst of 20. As on VyOS, established/related
handling precedes the zone rules, so it accepts echo replies, the errors that
path MTU discovery and traceroute rely on, and the later echo requests of a ping
already answered: the limit applies to new ICMP echo flows, not to every packet.
Apart from pairs that accept all traffic, no other IPv4 ICMP is permitted.

IPv4 and IPv6 permissions are independent. Omitted zone pairs default to deny,
and unmatched traffic within a listed pair is dropped. Internal IPv6 pairs
share an ICMPv6 allowance; exceptions replace that pair's complete rule list.
WAN IPv6 permits the listed error types, with neighbor discovery allowed to
the gateway. Keep ordered drops, such as GeoIP restrictions, before broader
allowances.

`firewall.nix` generates chains only for listed policies and owns the base
rules, NAT, MSS adjustment and conntrack helper. Loopback, established/related
traffic, DHCP/RA exceptions and traffic within a zone are handled before the
zone-pair rules. The GeoIP snapshot remains separate in `geoip-cn-ru.nft`.

Validate changes with the rule rendering check and both gateway VM checks shown below. They exercise
IPv4/IPv6 isolation, service exceptions, DHCP, TFTP, NAT, native application traffic and
firewall reloads. Inspect the applied policy with `nft list table inet gateway`;
rule comments identify services and purposes.

## Inspect live gateway state

After deploying the gateway configuration, connect with your existing SSH
administrator account and use `routerctl`. The command reads live kernel and
FRR state without changing rules, connections, routes, or counters.

```sh
ssh chris@10.1.2.5
routerctl list
sudo routerctl firewall | less -S
sudo routerctl nat
sudo routerctl connections
sudo routerctl bgp
sudo routerctl bgp-neighbors 10.254.0.1
sudo routerctl bgp-prefixes
sudo routerctl bgp-route 10.254.253.53/32
sudo routerctl route 10.254.253.53
sudo routerctl igmp
sudo routerctl mld
sudo routerctl pim
sudo routerctl multicast
sudo routerctl links
sudo routerctl qos
sudo routerctl vrrp
```

The firewall report includes all nftables tables, rule handles, packet counters,
and byte counters; it omits set elements to keep large blocklists readable. Use
`sudo nft list set inet spamhaus_drop drop_v4` to inspect a blocklist's contents.
NAT reports include the prerouting and postrouting rules and both IPv4 and IPv6
translations, with original and reply tuples from conntrack.

NAT rule counters count the first packet of each new connection. They do not
measure the connection's total traffic. Connection accounting records packets
and bytes in both directions for connections created after accounting is
enabled. Existing connections retain their state and acquire accounting when
they are replaced by new connections. Replacing firewall rules resets their
counters; reading a report does not reset them.

Use the native `watch` command for repeated samples, or JSON output for scripts:

```sh
sudo watch -d -n 2 routerctl nat
sudo routerctl --json bgp
ssh chris@10.1.2.5 'sudo routerctl --json mld'
```

Each report includes its timestamp, the native commands, their output, and exit
status. Commands have a timeout and each report captures at most 2 MiB of output.
A nonzero exit status and the JSON `incomplete` flag identify errors or partial
results, including output truncation. To inspect a larger table, run the displayed
native command directly with an appropriate filter. `bgp-route` accepts an IP
address for a longest-prefix match or a CIDR prefix for an exact lookup; `route`
accepts a destination IP for the kernel's selected path and source address.

The VRRP report shows the addresses on `bond0.20` and `bond0.10` alongside keepalived's process
state. The presence of `10.1.2.1/24` or `10.1.1.1/24` indicates local ownership; a running
keepalived process can also be in BACKUP or FAULT.

## What applies without rebooting

| Change | Activation behaviour |
| --- | --- |
| DHCP reservations, pools, options and PXE settings | Kea applies the configuration through its Unix control socket and returns the outcome to systemd. File-backed leases persist. |
| DHCP interfaces or Kea package | Kea restarts. It starts after networkd configures the links it serves. |
| Firewall/NAT | atomic nftables reload; existing conntrack entries persist |
| BGP policy/static routes | FRR integrated-config reload; affected peers/routes may reconverge |
| Addresses/routes/DHCP in `.network` files | networkd reload and affected-link reconfiguration; consumers are not restarted |
| `.netdev` / `.link` changes | pinned NixOS may restart networkd; some changes still need explicit recreation/replug |
| keepalived configuration | SIGHUP reload |
| Primary keepalived unit or package | restarts once after activation. The deploy waits for both VIPs if the primary can route. |
| FRR package | reloads. The new binary runs at the next restart or reboot. |
| Kernel/bootloader/early hardware changes | take effect at the next planned boot |

Before each `switch-to-configuration`, `gateway-ruleset-check` loads the new
generation's ruleset and guard into the running kernel with `nft --check`. The
build-time check runs in an in-process kernel and cannot see what the running kernel
rejects, so this check uses the running kernel. A failing check stops the switch before
anything is activated. `NIXOS_NO_CHECK=1` skips it.

The keepalived and Kea pre-switch checks validate the candidate files using
the candidate packages. The Kea check removes interface references from
its temporary copy because networkd creates new VLANs after activation.
Changing the interface set restarts Kea after its link target.
Configuration-only Kea reloads use the complete file and fail the switch
if the running daemon rejects it.

A configuration reload works under the hardened FRR unit because `LogsDirectory=frr`
gives `frr-reload.py` a directory for its log. Without that directory, every reload
fails and the new configuration is never applied.

VLAN ID changes, link renames, bond changes and deleting virtual interfaces need
special care. Networkd does not delete removed netdevs, and immutable attributes
cannot be applied to an existing device. Plan these changes with console access:
move traffic if possible, remove only the affected link, then reload networkd.
Do not routinely delete/recreate the bond or run a blanket network restart.
Deploy-rs rollback restores configuration, but cannot reconstruct every previous
kernel networking state or undo a lost upstream lease.

Normal deployments after installation use the existing deploy-rs rollback flow:

```sh
nix build .#nixosConfigurations.gateway.config.system.build.toplevel
nix build .#checks.x86_64-linux.gateway-firewall .#checks.x86_64-linux.gateway .#checks.x86_64-linux.gateway-apps
nix develop -c deploy .#gateway
```

Use a trusted or management client that can reach `10.1.2.5`, and keep a console
available for topology changes. The deploy account is `chris`, as on other NixOS
hosts, not the old `vyos` account. Automatic OS upgrades are disabled. The flake
lock pins packages, but changes to shared base modules or that lock also affect
this router; review its build before deploying. A single router still requires
an outage for its initial OS replacement and eventual kernel maintenance.

## Deliberate differences and retained limitations

- `rescue0` is the gateway's host-only out-of-band port, not a second VLAN 100
  interface. VyOS had `10.1.0.1/24` on both this unplugged NIC and VLAN 100;
  here it holds `10.1.254.50/24` in the `vrf-oob` VRF (table 1254), whose default
  route via Beefchunk's `10.1.254.1` never enters the main table. The firewall
  accepts only SSH through it and forwards nothing to or from it, and
  `net.ipv4.tcp_l3mdev_accept` lets sshd accept those connections. Cable it only
  for cutover and maintenance; the design is in the
  [out-of-band network](oob-network.md#gateway-oob-nic).
- WAN IPv6 DHCP/RA and prefix assignment to `dum99` are disabled by
  `ipv6WanEnabled` in `network.nix` until Hyperoptic fixes its failing advertised
  upstream gateway. Trusted and AV retain ULA addressing and advertisements
  for Matter, including site and Thread routes, with no IPv6 default route.
  IPv6 DNS advertisements remain disabled until the DNS VIP is reachable
  through the ICX. ISP global prefixes are not advertised to LANs. The planned
  /56 delegation settings remain provisioned; verify the lease/prefix when
  enabling WAN IPv6 because a new DHCPv6 DUID can change the ISP allocation.
- ROON (VLAN 60, `10.1.4.0/24`) is IPv4-only, as on VyOS: it has no link-local
  address or IPv6 forwarding, and every IPv6 pair involving the zone is denied.
  Its DHCP pool ends at `.239`. As on VyOS, its DNS is not intercepted; the zone
  may reach only `10.254.253.53`, not the legacy resolver address. Trusted,
  including WireGuard peers, may reach every ROON device. Only `_musc._tcp` is
  reflected from ROON, to Trusted; unlike VyOS's shared Avahi allow-list, ROON
  neither receives nor emits the Apple, printing, Thread or Matter services.
- AV (VLAN 40), the OTBR network (VLAN 1100) and the Matter controllers (VLAN 1101)
  extend to the Kubernetes nodes as on VyOS. `br40`, `br1100` and `br1101` each join
  the physical VLAN to one point-to-point VXLAN per node, between the gateway's
  `10.254.254.1` and the node's transit address. The bridges hold the addresses, zones,
  DHCP, router advertisements, multicast queriers and mDNS reflection.
  `access-vxlan.nix` names the VLANs and nodes and decides which interface serves a
  VLAN; the VNI is the VLAN ID times 100 plus the node's index. The firewall admits
  UDP 4789 only between those addresses.
- DNS interception redirects IPv4 trusted, AV and WireGuard requests to
  `10.254.253.53`, exempting both IPv4 DNS VIPs. IPv6 DNS interception is removed.
  Trusted and AV WAN policy blocks TCP and UDP port 853 for both families.
  The management NTP redirect matches
  `bond0.100`, correcting the old `bond0` match. NTP interception exempts the
  gateway's `10.5.0.10` and Beefchunk's `10.1.254.1`; only Servers and the
  Trusted LAN may reach the latter through transit. It covers the management LAN,
  Servers, Trusted, AV, Automation, ROON and WireGuard, but not Untrusted or Guest.
- chrony synchronises to NTS servers from PTB, Netnod and Cloudflare, with
  `uk.pool.ntp.org` as an unauthenticated pool. It uses the pool only while an NTS
  source is usable. Sources are restricted to IPv4 while `wan-ipv6.nix` keeps WAN
  IPv6 off, because chrony cannot reach the servers' IPv6 addresses.
- IPv6 from transit reaches the router only as ICMPv6; transit carries no IPv6
  routing or services. The obsolete container zone and
  its permissions for retired gateway applications are removed.
- Kernel warnings, authentication and sudo records, and daemon notices are
  forwarded to the existing TCP syslog collector through rsyslog, so they
  survive a compromised or wiped gateway. New connections from the WAN that
  the policy drops are logged, rate-limited to 6 a minute, with the prefix
  `gateway-wan-drop:`; other drops are counters only, as in
  `nft list table inet gateway`. Node exporter's systemd collector reports
  failed units, including `nftables` and `spamhaus-drop`.
- WAN router egress allows DHCP, resolver DNS, NTP (UDP 123, and 4123 for Netnod),
  NTS key exchange (TCP 4460), HTTPS, WireGuard, pings and IPv6 link-control traffic. WAN source validation is loose for both families
  to permit asymmetric routes. Traffic in from and back out of wan0 is never
  forwarded, so hosts on the ISP segment cannot relay through the WAN address.
  While WAN IPv6 is disabled, the WAN gets no router-advertisement, DHCPv6 or
  game-console exceptions.
- Routing fails closed. The `inet gateway` table always holds either the full
  policy or a small guard, and each change between them is one nft transaction.
  `gateway-guard.service` loads the guard before `network-pre.target`, so before
  networkd raises any link, and it has no stop action. `nftables.service` installs the
  guard first only when no table exists. The guard, marked by the table comment
  `fail-closed guard: policy not loaded`, drops everything received on or sent via
  wan0 except the DHCP client, and it drops all forwarding. It admits loopback, ICMP,
  established traffic, SSH from Trusted, the management LAN and the out-of-band VRF,
  BGP from the core and Katl peers, VRRP, and DHCP on the DHCP VLANs. While
  `wan-ipv6.nix` enables WAN IPv6, the guard also admits the WAN IPv6 DHCP client and
  the neighbour and router discovery messages on wan0. The full policy also holds the
  counter `policy_loaded`, which marks that the policy is loaded. Stopping nftables
  replaces the policy with the guard in one transaction, so the table is never empty.
  A failed start runs no `ExecStop`, so it leaves the table as it was: the guard that
  `ExecStartPre` installed, or the policy already loaded. nftables restarts with backoff
  and no start limit.
  wan0 has `ActivationPolicy=manual`, and `gateway-wan.service` raises it. That unit is
  bound to the wan0 device, checks the guard before each attempt and has no stop action, so
  a guard that cannot load keeps the WAN down while Trusted, the management LAN and the
  OOB port stay reachable. Forwarding is static in sysctl, so the ruleset alone decides
  what is routed. `rescue0`, `vrf-oob` and `spare0` set `IPv4Forwarding=no`, and VLAN 60
  sets `IPv6Forwarding=false`. ICMP redirects are ignored. Torrent ingress requires TCP destination NAT; public Roon
  ARC access is removed. The live CN/RU transit/WAN policy remains backed by
  the fixed snapshot in `geoip-cn-ru.nft`; refresh it deliberately from a trusted source.
- mDNS reflection is granted per service and direction between VLAN pairs,
  instead of through VyOS's one Avahi allow-list across every reflector
  interface; see [mDNS reflection](#mdns). Trusted's own HomeKit,
  AirPlay, printing and companion-link advertisements no longer reach AV.
  Legacy unicast mDNS queriers, which ask from ephemeral ports, are not served.
- Node exporter listens only on `10.5.0.11`. Routed pod access includes PDU
  and IPMI HTTPS certificate uploads, UniFi controller HTTPS at `10.1.0.23` and
  the existing Proxmox management ports.
- IPv4 PIM is passive on Trusted, AV and ROON. IPv6 PIM is passive on Trusted
  and AV. FRR remains the IGMP and MLD querier on those networks without
  sending PIM control traffic. IGMP is version 3 on Trusted and version 2 on AV and
  ROON. FRR queries from every address of an interface, so the firewall drops the
  Trusted queries that do not come from the VRRP address `10.1.2.1`.
- The pinned 6.18 kernel includes the 6.18.56 fix for
  [CVE-2026-98432](https://kernel.googlesource.com/pub/scm/linux/security/vulns/+/refs/heads/master/cve/published/2026/CVE-2026-98432.mbox).
  VyOS's temporary IPv4-options mitigation is therefore unnecessary here.
- Driver defaults replace the old offload/ring-buffer/sysctl performance tuning;
  flow control stays disabled on the bond members and WAN port, as on VyOS.
  CAKE retains 950 Mbit/s upload, 900 Mbit/s download, 20 ms RTT and NAT-aware
  per-host fairness. Validate throughput and latency on the actual hardware.
- TFTP listens through atftpd, with access constrained by the firewall.
  BIOS clients get `undionly.kpxe`, UEFI x86 clients get `ipxe.efi`,
  and iPXE clients get `http://10.5.0.8/boot.ipxe` on the servers subnet.
- Matchbox retains `10.5.0.8`, preserving DHCP/PXE references. UniFi discovery
  through DHCP and DNS points to the separate server at `10.1.0.23`.
- Kea probes each address with a ping before offering it, as VyOS's
  ping-check does, so a client holding a lease Kea has no record of keeps it.
- Root has a console password (1Password item "gateway root console") for
  PiKVM, COM1 and emergency mode, independent of the network and sops. SSH
  refuses root; deploys log in as `chris`. LLMNR is disabled.
- The WAN DHCP client sends a client identifier derived from the MAC; VyOS's
  dhclient sent none, so the ISP may assign a new address at cutover.
  ddclient corrects `ipv4.cbannister.casa` within five minutes.
- Not yet hardened, with the reason: BGP towards the core has no password or
  TTL security, because both need a matching Beefchunk change approved by the
  operator. WireGuard peers have no preshared keys, which need every client
  reconfigured. sshd listens on all addresses because binding specific ones
  would stop it accepting through `vrf-oob`; the firewall and fail-closed WAN
  restrict it instead.
- Updates are deliberate rather than automatic (`system.autoUpgrade` is off).
  Update the flake inputs and deploy at least monthly, and within a week of a
  security release for the kernel, OpenSSH, WireGuard, nftables, Kea or FRR.
- Before switching an existing NixOS application-container deployment, stop
  `container@matchbox` and any legacy `podman-*` application units. The native
  service uses the same host data path. Remove unused container/Podman netdevs
  during maintenance; networkd does not delete removed netdevs. Verify the exact
  `10.5.0.0/26` route on the ICX and inspect `systemctl status matchbox`.

## Installation and state transfer

For the desktop scripts, see the [offline cutover runbook](../infra/cutover/README.md).

Recovery access during cutover comes from the
[out-of-band network](oob-network.md), which does not depend on the gateway.

The live machine is a UEFI Intel i5-7500 with mlx4_en LAN and igb WAN NICs.
MAC-based links rename VyOS eth0/eth1 to lan0/lan1, eth3 to wan0, eth2 to spare0
and eth4 to rescue0, avoiding kernel ethN naming races.

The gateway configuration targets two Intel DC S3510 240 GB SSDs. Record the VyOS
EFI entry with `efibootmgr -v`, verify an independent backup and disconnect
the Samsung before installation. Keep it intact for rollback. Do not use
a cutover kit that targets the Samsung. Confirm the two SATA serials against
`infra/systems/gateway/disk-config.nix` before running disko.

Each disk has a 2 GiB ESP. The other partitions pair up as independent
Btrfs RAID1 filesystems for data and metadata. Root and `/var/lib` each
have 16 GiB. The 8 GiB log filesystem and 32 GiB PXE filesystem are
optional at boot. Matchbox and TFTP use separate subvolumes on the latter.
The 64 GiB Nix store can fill without taking space from DHCP leases.
About 85 GiB per disk remains unallocated. The root remains persistent.

Run `infra/tests/gateway-disks.sh` from the repository root on a KVM host.
It installs the gateway on sparse SATA images, compares both ESPs and
boots from fresh OVMF variables with both disks and each disk alone.
Each boot uses a disposable overlay. The VM simulates network readiness
to exercise boot counting without attaching the gateway to any network.
Check firmware failover separately on the OptiPlex.

Both ESPs must be mounted for updates. The initrd waits up to 15 seconds
for the second disk before allowing degraded startup. A missing SSD leaves
`/run/gateway-degraded` for diagnosis. Check `btrfs filesystem show` and
`btrfs filesystem usage` on each filesystem before recovery. Keep the
surviving disk authoritative. Never boot the stale member separately
after writes on the survivor. Replace the missing members, restore RAID1
for any single-copy chunks and verify a scrub before resuming normal
updates. Recreate the replacement ESP and reinstall the bootloader on
both drives. A mirror cannot recover deleted data or replace backups.

The installer is `nix build .#gateway-installer`, a minimal NixOS ISO that
carries the complete gateway system closure, because a failed gateway leaves
the network without the WAN a binary cache needs. On 2026-11-22 an installer
could not be built during a gateway outage for exactly that reason. Rebuild
and rewrite the USB stick after each gateway change that should be installable.
It accepts the operator's SSH key as root over `rescue0` at `10.1.254.50/24`
and provides `zstd`, `pv` and `partclone` for imaging. Consoles are available
on tty0 (PiKVM) and COM1 at 115200 (Avocent port 2).

For cutover, use the desktop scripts to add the encrypted migration archive
to the ISO before writing the stick. The base ISO alone lacks the gateway
identity and leases. Boot the prepared stick and run `sudo install-gateway --usb`.
After the passphrase and explicit erase confirmation it provisions both
configured SSDs, restores the staged files and verifies both boot partitions.
For a manual installation, mount the complete disko layout under `/mnt`,
including both ESPs, and stage the files before running `install-gateway`
without `--usb`.

Before the first NixOS boot:

1. Back up VyOS configuration, DHCP leases, WireGuard key, TFTP files and Matchbox
   data. Verify the UniFi migration to pve2 VM 203 and its PBS backups before
   retiring the old gateway controller. Preserve ownership when copying
   application state. Build the complete NixOS closure
   before cutover so application startup does not depend on WAN downloads.
2. WireGuard's existing key is encrypted in `secrets/gateway.yaml`. sops-nix
   decrypts it to `/run/secrets/gateway-wireguard`, readable by `systemd-network`;
   networkd starts after decryption and reloads when the secret changes. A
   decryption failure costs only WireGuard and the other secrets: links, VLANs,
   WAN and `rescue0` still come up. Preserve
   the current gateway's `/etc/ssh/ssh_host_ed25519_key` on the new installation
   (root-owned, mode `0600`), since its public key is the gateway recipient in
   `.sops.yaml`. Alternatively, obtain the new host's public key, convert it with
   `ssh-to-age`, update the gateway recipient and run
   `sops updatekeys secrets/gateway.yaml` and
   `sops updatekeys secrets/gateway-ddns.yaml` and
   `sops updatekeys secrets/gateway-cloudflare.yaml` using the existing gaming identity before cutover.
   `install-gateway` refuses to install unless the key is present, root-owned,
   mode `0600` and matches the recipient.
   Never commit the SSH private key. Verify WireGuard's public key still matches
   the existing clients. Edit the encrypted secret with `sops secrets/gateway.yaml`.
3. Copy `/config/containers/matchbox` to `/var/lib/gateway/matchbox`.
   The native Matchbox service owns that mounted state directory. UniFi state
   belongs to pve2 VM 203; keep the old gateway directories as a rollback backup.
4. Copy `/config/tftpboot` to `/var/lib/tftpboot`, including `ipxe.efi` and
   `undionly.kpxe`. Files must be world-readable (for example, mode `0644`) and
   directories world-searchable (`0755`); the TFTP service runs as `nobody`.
   Ownership can remain `root:root`. Check Matchbox's asset/profile paths and
   HTTP boot URL. The source repository does not contain these stateful assets.
5. Account for existing dynamic DHCP leases before starting a fresh DHCP server.
   Import active leases into Kea's memfile format with the configured subnet
   IDs (10 servers, 20 trusted, 30 guest, 31 untrusted, 40 AV, 50 automation, 60 ROON, 100 management), or temporarily
   reserve their addresses. Do not copy an ISC or dnsmasq lease file into Kea.
   The memfile is `/var/lib/kea/dhcp4.leases`. Stage a converted file for the
   `kea` service account before the first boot. Back up and retain
   `/var/lib/kea` across subsequent NixOS deployments.
   There must be only one authoritative DHCP server during cutover.

After the first boot, verify the applied Intel microcode in `journalctl -k -b`
and the hardware watchdog with `wdctl` and `systemctl show -p RuntimeWatchdogUSec`.
Compare BGP with a fresh VyOS `show ip bgp summary` captured before shutdown.
On 2027-01-02 the core peer `10.254.0.1` was established and all three Katl
peers were in Active. Require the core session and learned DNS and service
routes. Check the Katl sessions when the lab is online. Check IPv6 prefix
delegation only when `wan-ipv6.nix` enables WAN IPv6.

Then verify LACP members, VLAN MTUs, WAN lease and default route, DHCP renewals in each VLAN,
BIOS/UEFI/iPXE boot, WireGuard, UniFi adoption, mDNS/Thread, Roon discovery from
Trusted clients, blocked public Roon ARC access,
torrent forwarding and CAKE latency. Test guest/AV isolation from real clients too.
The isolated VM checks cover packet policy, native application startup, namespace
isolation and BGP route installation/withdrawal through an independent peer's
kernel routing table. `gateway-deploy` switches the running system to a new
generation over SSH and back, as deploy-rs and its magic rollback do, and checks
that administration through Trusted and `rescue0`, an open SSH session, both
VIPs and the WAN lease survive a routine switch. The check also covers the
keepalived restart on a package change and DHCP when a VLAN is added or removed.
The integrated run on 2026-12-05 measured a 3.9-second longest gap between
Trusted WAN ping replies during the package-change restart. The fabric fixture
uses a real LACP bond and gives the standby a separate path. Verify ISP negotiation,
physical switch compatibility and migrated application data during cutover.

## Staged UniFi OS Server

Provisioned on 2026-10-31 on `pve2` as VM **203**, named `unifi-os`: Debian 13,
2 vCPUs, 4 GiB RAM and a 50 GiB disk on `local-zfs`, with automatic boot enabled.
Systemd-networkd and systemd-resolved manage its networking. Its staging address
is reserved DHCP `10.1.0.23` (MAC `BC:24:11:B4:9C:2C`) on management VLAN 100,
and its UI is `https://unifi.cbannister.casa:11443/`. The authoritative DNS
records for `unifi.cbannister.casa.` and `unifi.` point to `10.1.0.23`, as does
the live gateway's DHCP controller discovery option on VLAN 100.
Proxmox tags the VM's `net0` on
`vmbr0`; the guest uses ordinary untagged Ethernet. Beefchunk carries VLAN 100
on LAG 3 toward pve2 (ports `1/1/39` and `1/1/41`) and LAG 4 toward the lounge
switch (ports `1/1/5` and `1/1/6`). NetBox records the uplinks and VLAN membership.
The AP at `10.1.0.22` and USW-Lite at `10.1.0.12` both respond directly from
the VM. The reservation is in `../vyos-config/config-parts/dhcp.sh` and was
applied and saved separately on the live gateway. SSH access is through `chris`
with the existing administrator SSH identity and passwordless sudo.

The official UniFi OS Server **5.1.42** bundle supplies Network **10.5.67** and
runs through the vendor's `uosserver.service`. Provisioning left it ready for
owner setup and a controller backup import. Devices have migrated to this
server; the legacy VyOS controller is retired and `10.5.0.10` now serves NTP.

Bootstrap configuration is archived in `/var/lib/unifi-provision/bootstrap`.
Cloud-init is disabled after provisioning and its host-side snippet dependency
and bootstrap media are detached. The VM's system disk holds its runtime
configuration, so a PBS restore does not require the original Proxmox snippet.

### PBS protection

- Storage `pbs-pve2` uses server `10.1.1.32`, datastore `tank`, namespace `pve2`.
  Backup group `vm/203` is separate from `pve`'s groups in the root namespace.
- PBS identity `pve2-backup@pbs!pve2` has access only to `/datastore/tank/pve2`.
  Reading the root namespace with this identity was verified to fail. The old,
  disabled `pbs` storage entry on pve2 was left unchanged.
- Job `backup-unifi-pve2` snapshots **only VM 203** at `01/2:15`, every two hours
  on odd hours at `:15`. Both hosts use `Europe/London`; pve's existing PBS job
  runs on even hours at `:00`.
- Retention keeps the last 7, daily 14, weekly 3 and monthly 6 backups. Both
  initial snapshots passed PBS data verification. The final snapshot's extracted
  VM configuration also confirms it has no external bootstrap dependency.
  Snapshot `vm/203/2026-10-31T13:26:53Z` includes the VLAN 100 NIC tag and passed
  PBS data verification after the management-network move.
- Root-only `/var/lib/unifi-provision/legacy-recovery` contains a stopped-state
  archive of the old controller and its latest automatic `.unf` backup. These
  files are also protected by the VM's PBS backups; they are not imported into
  UniFi OS Server automatically.

### Legacy controller recovery

The VyOS controller failed on 2026-10-31 after a forced shutdown left an orphaned
Podman storage container and files in its unmounted `merged` directory. Those
files prevented Podman from replacing the container. The persistent UniFi data
was intact. Recovery preserved the state under
`/config/containers/unifi-recovery-20261031`, moved the orphaned root there,
removed only UniFi's orphaned storage record, and restarted its existing 9.5.21
image. Its status endpoint subsequently reported `up: true` with no restart loop.

The generated VyOS unit gives shutdown only five seconds. A systemd drop-in
extends Podman's shutdown grace to 90 seconds and the unit timeout to 120 seconds.
It also removes the stopped container during `ExecStop`, before systemd tears
down the cgroup containing its fuse-overlayfs helper. A graceful restart with
this ordering succeeded, and the controller's status endpoint reported healthy.
The persistent source is
`/config/systemd/vyos-container-unifi.service.d/50-shutdown-grace.conf`;
`/config/scripts/vyos-postconfig-bootup.script` installs it into `/run` after
VyOS applies its configuration. The hook's original copy is in the recovery
directory. Other gateway containers were not restarted.

After verifying migration to `10.1.0.23`, retire the old VyOS controller.
The NixOS gateway has no UniFi application. The retired controller address
`10.5.0.10` is reused by NTP; the current UniFi server is `10.1.0.23`.

References: [networkctl reload](https://www.freedesktop.org/software/systemd/man/latest/networkctl.html),
[netdev lifecycle](https://www.freedesktop.org/software/systemd/man/latest/systemd.netdev.html),
[Kea DHCPv4 configuration](https://kea.readthedocs.io/en/kea-3.2.1/arm/dhcp4-srv.html).
