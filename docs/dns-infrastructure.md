# DNS Infrastructure Documentation

## Overview

The DNS infrastructure uses an anycast Virtual IP (VIP) setup with three redundant DNS nodes (dns1, dns2, dns3) providing high availability DNS services to the home network. All nodes are configured to advertise `172.53.53.53` and `10.254.253.53` via BGP during the migration to private addressing, and clients automatically connect to the nearest/healthiest node.

[`lib/network.nix`](../lib/network.nix) defines `dnsVip`, the IPv4 resolver
address for static clients, and `legacyDnsVip`, the compatibility address.
The gaming, builder, ash, and trusted-backup configurations reference `dnsVip`.
The DNS role serves both values by default. Each DNS host uses its own
Knot Resolver instance on loopback for system lookups, including Blocky's blocklist downloads.

## Architecture

```
Client Query (any configured IPv4 VIP)
    ↓
DNSdist (Load Balancer & Router)
    ↓
    ├─→ Local Bind (static forward zones, replicated DHCP forward/reverse zones)
    ├─→ K8s Bind (cbannister.xyz, rociobolanos.com)
    ├─→ Local Blocky (filtered networks) → Local Knot Resolver
    └─→ Local Knot Resolver (unfiltered networks)
```

## Components

### 1. Virtual IP (VIP)
- **IPv4**: Each address in `services.dnsVip.ipv4Addresses`, assigned as a `/32`: `172.53.53.53/32` and `10.254.253.53/32`
- **IPv6 (local only)**: `fd74:f571:d3bd:53::53/128`
- Configured on dummy interface `dnsvip` on all three nodes
- All IPv4 VIPs are advertised and withdrawn together via BIRD/BGP according to node health; the IPv6 VIP is not advertised.

#### Migrate to another IPv4 VIP

The private DNS anycast VIP `10.254.253.53/32` is
[recorded in NetBox](https://netbox.cbannister.xyz/ipam/ip-addresses/85/)
within the infrastructure VIP pool `10.254.253.0/24`.
All three nodes inherit `services.dnsVip.ipv4Addresses` from the DNS role,
which reads the shared values:

```nix
let
  network = import ../../lib/network.nix;
in
{
  services.dnsVip.ipv4Addresses = [
    network.dnsVip
    network.legacyDnsVip
  ];
}
```

Static resolver settings must reference `network.dnsVip` instead of copying
its address. To stage another migration, add the replacement to
`services.dnsVip.ipv4Addresses` on all three nodes before changing `dnsVip`
in the shared file. Each served address is assigned to `dnsvip`, listens on
UDP and TCP port 53, and is advertised through BGP.
After deploying, verify that the upstream router accepts each `/32` and query
each VIP with `dig @<vip> gateway.cbannister.casa +short` and
`dig +tcp @<vip> gateway.cbannister.casa +short`. Both queries must return
`10.254.254.1`.

Update client DNS settings and any address-specific firewall rules before
removing the old address from the list. The fabric forwarding rule in
`infra/systems/trusted-backup/routing.nix` already permits the private VIP through
its `10.0.0.0/8` destination range. Removing an address removes its interface
assignment, DNS listener, and BGP announcement after deployment.

#### Identify remaining legacy VIP clients

While `network.legacyDnsVip` is still served, each DNS node counts incoming
IPv4 UDP and TCP packets addressed to its legacy VIP on port 53. A temporary
nftables input rule logs their packet headers, including the source IP,
under the prefix `legacy-dns-vip:`. It logs up to 10 packets per minute per
node with a burst of 20. DNS payloads and query names are excluded. Logging
has no effect on DNS routing, filtering or response handling.

Run these commands on each of dns1, dns2 and dns3 to find the remaining
source addresses over the last seven days and inspect the packet counter:

```bash
sudo journalctl _TRANSPORT=kernel --since '7 days ago' -o cat --grep 'legacy-dns-vip:' \
  | sed -n 's/.* SRC=\([^ ]*\) .*/\1/p' | sort | uniq -c | sort -nr
sudo nft list chain inet legacy-dns-vip input
```

The log counts are sampled packet counts. A TCP connection may generate
several entries. The counter includes all matching packets before the
logging rate limit and resets when nftables reloads or the host reboots.
Check all three nodes because anycast can send clients to different nodes.
Look up source addresses in DHCP leases or NetBox and update the
corresponding client configurations to use `network.dnsVip`.

After migrating the clients, check that all three nodes see no more legacy
traffic apart from deliberate tests. A week is a useful starting point for
devices that connect intermittently. Check the counters as well as the logs
and account for reboots and reloads during that window. Then remove the legacy VIP
from the default `services.dnsVip.ipv4Addresses` list and remove obsolete
address-specific firewall rules. The input logging table disappears when
the corresponding address is removed from the configured VIP list. Deploy
the nodes one at a time, verify the private VIP after each deployment and
confirm the legacy route and listener are gone.

### 2. DNS Nodes
- **dns1**: `10.254.53.0/31` (Brocade peer: `10.254.53.1`)
- **dns2**: `10.254.53.2/31` (Brocade peer: `10.254.53.3`)
- **dns3**: `10.254.53.4/31` (Brocade peer: `10.254.53.5`)
- Each DNS NIC uses its own `/31` point-to-point link carved from `10.254.53.0/24` for direct eBGP peering.

All three DNS nodes use Chrony with the gateway (`10.5.0.10`) as the preferred
and trusted time source. Beefchunk (`10.1.254.1`) is used only when the gateway
is unavailable or otherwise unselectable. Trusting the gateway also resolves
disagreement between the two time sources without requiring a third source.

### 3. DNSdist (Frontend Load Balancer)
- Listens on every configured IPv4 VIP on UDP and TCP port 53, plus the local IPv6 VIP
- Health check listener: `127.0.0.1:5380` (for node health monitoring)
- Routes queries based on source IP and domain patterns
- Exposes Prometheus metrics on `127.0.0.1:5383` for the node-local scraper. Both public pools leave response caching to Knot.
- For Blocky, dnsdist replaces client-provided EDNS Client Subnet (ECS) data with the source IPv4 /32 or IPv6 /128. Blocky uses that address for its query logs and strips ECS before forwarding to Knot.

**Backend Pools:**
- **bind**: Local Bind server (`127.0.53.10:53`)
- **k8s**: Kubernetes Bind server (`10.45.0.55:53`)
- **blocky**: Local Blocky ad-blocker (`127.0.53.20:53`)
- **recursive**: Local validating recursive resolver (`127.0.53.30:53`)

**Backend Health Checks:**
DNSdist performs "lazy" health checks on backends:
- Monitors real query traffic as health probes
- Uses synthetic checks to confirm suspected failures and detect recovery
- Each backend has individual health check settings
- Blocky is checked with a deterministic local denylist entry, independently of Internet connectivity
- Knot Resolver is checked with its built-in `localhost.` record

**Routing Rules** (processed in order):
1. `resolver.arpa` → NODATA. The iCloud Private Relay mask names → NXDOMAIN.
2. Automation and Untrusted sources → Knot Resolver before private zones.
3. DHCP lease and reverse zones, the OOB reverse zone and the Roon NAS exception → Bind.
4. IPv4 Guest and Roon subnets → Knot Resolver.
5. `unifi` and `cbannister.casa` → Bind. `cbannister.xyz` and `rociobolanos.com` → K8s.
6. Trusted and WireGuard clients → Blocky, with SERVFAIL if the Blocky pool is unavailable.
7. AV and other clients → Knot Resolver.

### 4. BIRD (BGP Routing)
- Manages dynamic routing advertisement of VIPs
- The health check controls all IPv4 VIP routes through `dnsvip_direct`.
- Every configured IPv4 VIP is exported through BGP; IPv6 is not advertised.
- BGP uses local AS `65110` and peers with the directly connected upstream gateway in AS `65001`.
- When enabled: the direct VIP routes become available to BGP for export.
- When disabled: BGP withdraws all VIP announcements.
- Provides automatic failover between nodes
- Each node uses a dedicated point-to-point link toward the Brocade ICX7250.
- BIRD proposes a 15-second hold time and a 5-second keepalive interval. The negotiated hold timer covers silent node failures when the health checker cannot withdraw routes.

#### Brocade ICX7250 configuration

Each DNS VM connects to its own `/31` VLAN on the Brocade. FastIron 9 automatically associates a VE interface with the VLAN (no explicit `router-interface ve` command needed) once the `interface ve <id>` stanza exists.

Example for `dns1` (repeat for `dns2`/`dns3` with the appropriate VLAN ID, hypervisor trunk, and `/31` addresses):

```text
conf t
!
vlan 3101 name DNS1-PTP
 tagged ethernet <port>         ! Trunk to the hypervisor hosting dns1; NetBox records which
 exit
!
interface ve 3101
 ip address 10.254.53.1 255.255.255.254
 exit
!
```

Key points:
- Use one VLAN/VE per DNS node so each link is isolated.
- Tag the VLAN on the trunk to the hypervisor that hosts the VM; the hypervisor bridges it to the VM's NIC.
- In the upstream BGP configuration (local AS `65001`), configure an eBGP neighbor for each DNS node using remote AS `65110`; verify that the switch learns every configured IPv4 VIP as a `/32` from all healthy nodes.

### 5. Backend Services

**Bind (Local Authoritative DNS)**
- Listens on: `127.0.53.10:53` and the node's `10.254.53.x:53` address
- Hosts zones:
  - `cbannister.casa` (home domain)
  - `vpn.cbannister.casa` (dynamic IPv4 apex, primary on dns1)
  - `unifi` (network management)
  - `dhcp.cbannister.casa` (secondary)
  - Reverse zones for `10.1.0.0/24`, `10.1.1.0/24`, `10.1.2.0/24`,
    `10.1.3.0/24`, `10.1.4.0/24`, `10.1.31.0/24`, `10.1.50.0/24` and `192.168.2.0/24` (secondaries)

The static parent delegates `vpn.cbannister.casa` to dns1, dns2 and dns3.
The gateway publishes its WAN IPv4 address to dns1 (`10.254.53.0`) every time
ddclient detects a change. Only the apex A record accepts signed updates from
`gateway-ddns`. The SOPS key lives in `secrets/vpn-ddns.yaml` and the VyOS copy
in `config-parts/vpn-ddns.sops.yaml`. Rotate both together until cutover.
The primary seeds the zone once. Preserve its zone file and journal together
under `/var/lib/bind`. Secondaries serve the last copy for up to 30 days without
a successful refresh. Compare the SOA serial and A record directly on
`10.254.53.0`, `10.254.53.2` and `10.254.53.4` after a change.

The writable BIND primary for the DHCP zones is at `10.5.0.53`. Until cutover it is
the `dhcp-dns` container on the VyOS gateway, which dhcpd updates by DDNS with a local
TSIG key; the NixOS gateway takes over the same address, zones and key name, where Kea D2
updates it. Each DNS VM stores its secondary zones and journals under `/var/lib/bind` and
answers locally. Queries are not forwarded to the gateway. During a gateway outage, each
VM can continue serving and restart from disk until the zones' 30-day SOA expiry interval
elapses without a successful refresh. Static forward zones and the VIP health check remain
independent of gateway DNS.

No reverse zone is hardcoded except the OOB zone, so the obsolete `10.1.8.0/24` zone is
gone. PTR records follow active DHCPv4 leases, including reservations; static
addresses and inactive reservations are not published, and a host's name appears when its
lease next commits. See
[DHCP DNS operations](gateway.md#dhcp-dns) for names, rollout, persistence and
verification commands.

**Blocky (Ad-Blocking DNS)**
- Listens on: `127.0.53.20:53`
- Checks each filtered request against current policy and sends permitted queries to Knot Resolver over loopback. Blocky's DNS response cache is disabled. Blocked answers carry a 60-second TTL, so clients can still cache them briefly.
- Blocklists: ads, fake news, gambling
- The HTTP API and metrics listen only on `127.0.0.1:4000`. Use a local connection or SSH tunnel for administration.
- Fast startup loads the local health record and any lists cached in `/var/cache/blocky/lists` before refreshing remote sources. Each node owns its cache. The health check verifies local blocking even on first boot when no downloaded lists are available. Monitor list counts and refresh failures separately.

**Knot Resolver (Recursive DNS)**

- Listens only on `127.0.53.30:53`. It performs iterative resolution using root hints and validates DNSSEC with the packaged root trust anchors.
- Owns the only recursive response cache on each node, a persistent `128M` LMDB cache in `/var/cache/knot-resolver`. Filtered and unfiltered clients share the underlying DNS data. Synthesized Blocky answers never enter this cache.
- When an authority is unreachable, Knot can serve records up to one day past expiry. Retries can take roughly four seconds. The locally patched Blocky package applies a shared six-second timeout across the UDP exchange, TCP fallback and retries to Knot. dnsdist allows seven seconds for Blocky and six for direct Knot queries. Clients with shorter timeouts may retry first.
- Rebinding protection rejects private A and AAAA records from Internet servers without domain exceptions. Internal BIND zones bypass recursion, so cluster records such as `plex.cbannister.xyz` can resolve to a private gateway address. The protection does not check embedded address hints in HTTPS or SVCB records.
- An nftables rule blocks resolver-originated UDP and TCP DNS to private, shared, loopback and link-local destinations and to every configured IPv4 VIP. Knot Resolver returns NXDOMAIN locally for `cbannister.casa` and `unifi`. DNSdist handles client lookups for those zones via BIND where allowed by the existing routing policy.
- Internet recursion requires outbound UDP and TCP port 53 from each node. Knot Resolver uses QNAME minimisation to limit the part of each name exposed to delegation servers. Iterative queries to Internet authorities use cleartext DNS.

## Health Check System

The health check runs as a transient unprivileged user. It can query DNS over
loopback and uses the `bird` group to access BIRD's control socket for VIP
withdrawal and recovery.

### Purpose
The VIP health check is designed to detect **node-level failures** only:
- ✅ dnsdist service down/crashed
- ✅ dnsdist misconfigured and can't route
- ✅ Critical local services (Bind, Blocky or Knot Resolver) not functioning
- ✅ Blocky's filtering engine not enforcing its local denylist

BGP handles loss of the peer connection independently of the local DNS probes.

The health check should **NOT** withdraw VIP for:
- ❌ Internet outages (local DNS should continue working)
- ❌ Failures reaching Internet authoritative servers while local services still respond

### Implementation
**File**: `roles/dnsVip/dns-ha.nix`

**Health Check Queries**:
- `gateway.cbannister.casa` through dnsdist must return exactly `10.254.254.1`, validating dnsdist → Bind → local zone.
- `blocky-healthcheck.invalid` through dnsdist's localhost health listener must return exactly `0.0.0.0`, validating the filtered client routing path, backend availability and local filtering engine. This query bypasses dnsdist's packet cache.
- `localhost.` directly through Knot Resolver must return exactly `127.0.0.1`, validating its local DNS listener.
- The Blocky test name is a deterministic local denylist entry and does not depend on a downloaded list or Internet resolution.

**Configuration**:
- Check interval: 5 seconds
- Failure threshold: 3 consecutive failures
- Success threshold: 2 consecutive successes
- DNS timeout: 2 seconds
- Query port: 5380 (localhost health check listener)

**Advertisement and recovery**

BIRD starts with `dnsvip_direct` disabled. On every pass the monitor reads the
protocol state from BIRD and runs the three DNS checks. Two consecutive passes
allow the monitor to enable a down protocol. Three consecutive failures cause
it to disable an up protocol. Each action is verified on the next poll and
retried if needed. An unreadable BIRD state is logged. The monitor continues
the DNS checks and waits until it can read the protocol state again before
acting. Restarting the monitor alone leaves a healthy advertisement in place.

The monitor sleeps five seconds after each set of probes. With quick replies,
withdrawal takes about 10–15 seconds and recovery takes about 5–10 seconds,
plus routing convergence. Probe and control socket timeouts add to those times.
dnsdist starts after the backends and stays running across their restarts.
The packaged service checks the complete generated configuration with
`dnsdist --check-config` before starting.

### Design Decision: Why Local Queries?

**Previous Implementation** (❌ PROBLEMATIC):
- Queried `google.com`
- When internet went down → query failed
- After 3 failures → VIP withdrawn
- **Result**: Entire DNS infrastructure down, even though local DNS should work

**Current Implementation** (✅ CORRECT):
- Validates the dnsdist → Bind path, Blocky's local filtering path, and Knot Resolver's local listener
- Verifies exact expected answers rather than only checking `dig`'s exit status
- Uses no external DNS dependency
- VIP stays up during internet outages
- Withdraws the node's VIP advertisement if either critical local path fails

**Why This Approach**:
1. **Separation of Concerns**: Health checking ≠ monitoring
   - Backend health monitoring is handled by dnsdist's built-in checks
   - Internet connectivity monitoring should be separate (Prometheus/alerting)
   - VIP health checks validate only deterministic local service behavior

2. **Simplicity Over Sophistication**:
   - Exact answers to local queries are predictable
   - No complex internet detection logic needed
   - Easier to debug and understand

3. **Correct Failure Modes**:
   - Internet down → Local DNS continues working ✅
   - dnsdist down → VIP withdrawn ✅
   - Bind down → VIP withdrawn ✅
   - Blocky filtering down → VIP withdrawn ✅
   - Internet authorities unreachable but local services respond → VIP stays up ✅

4. **Routing Behavior**:
   - DNSdist processes rules in order
   - Domain rules match before source IP rules
   - Query for `gateway.cbannister.casa` from `127.0.0.1` matches domain rule first
   - Routes to the Bind pool, ensuring the local DNS path is tested
   - The health listener's Blocky probe follows the same pool availability rules as filtered clients and fails closed when Blocky is unavailable
   - dnsdist retries a failed Blocky backend every five seconds

## File Structure

```
roles/dnsVip/
├── default.nix                      # Main VIP orchestration
├── dns-ha.nix                       # Health check daemon (CRITICAL)
├── dnsdist.nix                      # DNSdist service config
├── bind.nix                         # Bind service config
├── blocky.nix                       # Blocky service config
├── knot-resolver.nix                      # Iterative resolver and DNSSEC config
├── bird.nix                         # BIRD routing config
└── files/
    ├── dnsdist/
    │   └── config.lua               # DNSdist routing rules & backend health
    └── bind/zones/
        ├── db.cbannister.casa       # Home domain zone
        └── db.unifi                 # Unifi zone

dns/systems/
├── dns1/default.nix                 # nodeIp: 10.254.53.0
├── dns2/default.nix                 # nodeIp: 10.254.53.2
└── dns3/default.nix                 # nodeIp: 10.254.53.4
```

DHCP forward and reverse copies are persisted in `/var/lib/bind` on each VM.
The shared network definitions and gateway primary are in `roles/dhcp-dns/`.

Kubernetes authoritative zones are configured once in
`services.dnsVip.kubernetesDomains` in `roles/dnsVip/default.nix`. DNSdist
routes every listed zone to the shared Kubernetes backend and uses the first
zone for its backend health check.

## Deployment

From the repository root, deploy one DNS node with `nix develop --command deploy ./dns#dns1`.

On that node, run `sudo dns-vip-ready --wait 120s` before deploying the next
node. This command waits for the three local health probes to succeed, the BGP
session to be established, and every configured IPv4 VIP to be exported by
BIRD. It exits unsuccessfully if readiness is not reached within the timeout.
Run `sudo dns-vip-ready` for a single readiness check.

On the node, `dig @127.0.53.30 . DNSKEY +dnssec` should return `NOERROR` and the `ad` flag. `dig @127.0.53.30 dnssec-failed.org A +dnssec` should return `SERVFAIL`. Repeat against the VIP from filtered and unfiltered networks before rolling out to the other nodes.

## VM test

Run the DNS VIP integration test with:

```bash
nix build ./dns#checks.x86_64-linux.dns-vip
```

The test boots a DNS node and a BGP peer/client. It checks UDP and TCP queries,
adding a second VIP, health-based withdrawal and recovery of both routes,
listener restart, removal of the old VIP, and repeated configuration activation.
It verifies legacy VIP source attribution over UDP and TCP, scope to the
legacy address, and removal of the diagnostic table after migration.
It also checks DNSSEC acceptance and rejection through both public lookup paths,
blocked resolver egress to the LAN, VIP withdrawal when Knot Resolver stops,
and cached answers after a resolver restart with the test authority offline.
A test HTTP server delays list downloads to check initial filtering and
cached list recovery. The test also covers BIRD state changes and restarts,
independent BIND and Blocky recovery, forward and reverse lookups, AV
split DNS, IPv4 and IPv6 filtered client attribution, blocked-answer TTLs, rebinding
protection, split-horizon cluster records and stale answers with the authority offline.
It also tests readiness and VIP withdrawal when the dnsdist user cannot reach
Blocky, even while Blocky remains directly queryable. It checks that vmagent
scrapes the local metrics endpoints, preserves dnsdist's labels and sends
remote writes, and that clients cannot reach the local metrics ports.
It uses no external DNS services.

## Monitoring

### Metrics
- **Node-local vmagent** scrapes Blocky, dnsdist, node_exporter and Knot Resolver, then writes through the internal VMAuth VIP. Blocky, dnsdist and node_exporter listen on loopback (ports 4000, 5383 and 9100) and retain their existing instance labels. Knot is scraped over `/run/knot-resolver/kres-api.sock`. A socket ACL failure can interrupt scraping while DNS continues to serve queries. Check all four jobs at `http://127.0.0.1:8429/targets` on each node.
- **DNS VIP probes** query the VIP from Kubernetes. DNS node exporter samples that stop arriving trigger `DNSNodeMetricsMissing` after the absence persists.
- **Per-node DNS diagnostics** run every minute using `dns-monitoring.timer`.
  The node exporter textfile collector exposes `dns_filtered_probe_success`
  for the blocked local name and the permitted public name `example.com.`.
  Both probes originate from `127.0.0.2` and use the trusted-client filtering
  rules in dnsdist. Public lookup failures are diagnostic only.
  `dns_bgp_established` and `dns_bgp_vip_exported` report the session and
  each configured VIP. `dns_bind_zone_up` and `dns_bind_zone_serial` report
  authoritative SOA queries for each local zone. For secondary zones,
  `dns_bind_zone_expiry_timestamp_seconds` is the actual BIND expiry deadline,
  or zero if unavailable. `dns_monitoring_last_run_timestamp_seconds` records
  the last complete sample. Inspect the metrics via `curl -s localhost:9100/metrics`
  and force a fresh collection with `systemctl start dns-monitoring.service`.
- **Vector**: Ships structured journal events to VictoriaLogs and exports internal metrics on `http://<node-ip>:9598/metrics`
- **Health Check**: Logs to systemd journal (`journalctl -u dns-healthcheck`)

The internal VMAuth VIP at `10.45.0.26:8427` accepts traffic from the three DNS
VM source IPs. VMAuth routes `/api/v1/write` to tenant 0. The DNS nodes use
plain HTTP on this internal path and require no write credentials. The agent
buffers pending writes on disk in `/var/cache/vmagent` while the cluster is
unavailable.

### Health Check Logs
```bash
# View health check status
journalctl -u dns-healthcheck -f
journalctl -u knot-resolver

# Check BIRD protocol status
birdc show protocols dnsvip_direct
birdc show protocols dnsvip_bgp
birdc show route export dnsvip_bgp

# Check DNSdist stats
curl -s http://localhost:5383/metrics

# Test health check endpoint directly
dig @127.0.0.1 -p 5380 gateway.cbannister.casa +short
dig @127.0.0.1 -p 5380 blocky-healthcheck.invalid +short
dig @127.0.53.30 localhost. A +short
```

## Troubleshooting

### VIP Not Advertising
1. Check health check service: `systemctl status dns-healthcheck`
2. Check health check logs: `journalctl -u dns-healthcheck -n 50`
3. Run the three local health queries above.
4. Check BIRD status: `birdc show protocols`
5. Verify dnsdist is running: `systemctl status dnsdist`
6. Verify Bind is running: `systemctl status bind`

### DNS Queries Failing
1. Check if VIP is up: `ip addr show dnsvip`
2. Check dnsdist is listening: `ss -tlnp | grep 5380`
3. Check backend health: Review dnsdist logs
4. Test each backend directly:
   ```bash
   dig @127.0.53.10 gateway.cbannister.casa  # Bind
   dig @127.0.53.20 google.com               # Blocky
   dig @10.45.0.55 cbannister.xyz            # K8s
   ```

### Internet Down But DNS Should Work
**Expected behavior**: VIP should stay up, local queries should work
- Local domains (*.cbannister.casa, unifi) → Should resolve ✅
- External domains → May fail if all backends down ⚠️
- Health check → Should pass (queries only deterministic local paths) ✅

If VIP goes down when internet fails, health check may be misconfigured.

## Philosophy for Critical Infrastructure

When working with DNS or other critical network infrastructure:

1. **Favor Simplicity**: Complex logic = more failure modes
2. **Separate Concerns**: Health checks ≠ monitoring ≠ alerting
3. **Think About Failure Modes**: What should actually bring down a service?
4. **Avoid Cascading Failures**: One system's failure shouldn't break everything
5. **Test Edge Cases**: What happens when internet is down? When one backend fails?
6. **Monitoring Layers**:
   - Health checks → Withdraw VIP if node broken
   - Backend health checks → Route around failed backends
   - Prometheus/Alerts → Notify about degraded state

## Future Considerations

### Potential Improvements
- **Prometheus alerting**: Alert when backends unhealthy but VIP still up
- **Rate limiting**: Add rate limiting rules to dnsdist
- **Logging**: Enhanced query logging for specific networks

### Not Recommended
- ❌ Making health check query external domains (breaks during internet outages)
- ❌ Complex internet detection logic (adds fragility)
- ❌ Mixing external-connectivity status into the local VIP-advertisement decision

## Change Log

### 2026-09-29: Filtering Reliability and Observability
**Problem**: Blocky upstream timeouts marked the filtering backend down, and trusted clients then failed open to unfiltered Cloudflare. Several list sources were broken or redundant, filtered and unfiltered pools shared one packet cache, and Vector was not active on the DNS nodes.

**Solution**:
- Added a deterministic local Blocky health-check domain and exact-answer VIP checks.
- Changed protected clients to fail closed when Blocky is unavailable.
- Separated filtered and unfiltered dnsdist caches.
- Repaired the Yoyo source, made local list entries explicit files, and removed empty/redundant sources.
- Activated Vector on all DNS nodes.

### 2025-10-22: Health Check Fix
**Problem**: Health check queried `google.com`, causing VIP to withdraw during internet outages even though local DNS should continue working.

**Solution**: Changed health check to query `gateway.cbannister.casa` (local Bind zone).

**Impact**:
- VIP now stays up during internet outages ✅
- Local DNS resolution continues working ✅
- Health check still detects actual node failures ✅

**Modified File**: `roles/dnsVip/dns-ha.nix` (line 36)
