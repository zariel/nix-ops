{ pkgs }:

let
  legacyVip = (import ../../lib/network.nix).legacyDnsVip;
  writeReceiver = pkgs.writeText "dns-test-remote-write.py" ''
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    from pathlib import Path
    from time import sleep

    class Receiver(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/ads.txt":
                self.send_error(404)
                return
            # Simulate a slow download while the local health record must work.
            Path("/run/list-requested").touch()
            while not Path("/run/list-ready").exists():
                sleep(0.2)
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"downloaded-ad.invalid\n")

        def do_POST(self):
            if self.path != "/api/v1/write" or self.headers.get("Authorization"):
                self.send_error(403)
                return
            body = self.rfile.read(int(self.headers.get("Content-Length", "0")))
            if not body:
                self.send_error(400)
                return
            self.send_response(204)
            self.end_headers()

    ThreadingHTTPServer(("0.0.0.0", 8480), Receiver).serve_forever()
  '';
  signedZone = pkgs.runCommand "dns-vip-test-zone" { nativeBuildInputs = [ pkgs.bind ]; } ''
    mkdir -p "$out"
    origin=resolver-test.example.net.
    cat > zone <<'EOF'
    $TTL 600
    @ IN SOA ns hostmaster 1 60 60 3600 60
    @ IN NS ns
    ns IN A 192.0.2.54
    valid IN A 192.0.2.80
    bogus IN A 192.0.2.81
    stale 5 IN A 192.0.2.84
    stale-tcp 5 IN A 192.0.2.84
    stale-unfiltered 5 IN A 192.0.2.84
    attribution IN A 192.0.2.83
    private IN A 10.45.0.11
    private IN AAAA fd74:f571:d3bd:20::20
    EOF
    key=$(dnssec-keygen -a ECDSAP256SHA256 -f KSK "$origin")
    dnssec-signzone -S -z -n 1 -o "$origin" -s 20200101000000 -e 20400101000000 -f signed zone
    cp "$key.key" "$out/trust-anchor"
    # Change one RRset after signing so the validator has to reject it.
    sed 's/192\.0\.2\.81/192.0.2.82/' signed > "$out/zone"
  '';
in

pkgs.testers.runNixOSTest {
  name = "dns-vip";

  defaults = {
    networking.useNetworkd = true;
    networking.firewall.enable = false;
    virtualisation.memorySize = 768;
    environment.systemPackages = [ pkgs.dnsutils ];
  };

  nodes = {
    dns =
      { lib, ... }:
      {
        imports = [
          ../../roles/dnsVip
          ../../roles/server/vector.nix
        ];

        networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = "10.254.53.0";
            prefixLength = 31;
          }
        ];
        # The client VM also stands in for the cluster's authoritative BIND.
        networking.interfaces.eth1.ipv4.routes = [
          {
            address = "10.45.0.55";
            prefixLength = 32;
            via = "10.254.53.1";
          }
        ];

        services.dnsVip = {
          enable = true;
          ipv4Addresses = [ "${legacyVip}" ];
          nodeIp = "10.254.53.0";
          bgpPeerIp = "10.254.53.1";
        };
        services.vmagent.remoteWrite.url = "http://10.254.53.1:8480/api/v1/write";
        services.prometheus.exporters.node.enable = true;
        services.dnsVip.monitoring.allowedProbeName = "valid.resolver-test.example.net.";
        services.bind.zones."dhcp.cbannister.casa".masters = lib.mkForce [ "10.254.53.1" ];
        services.knot-resolver.settings = {
          dnssec.trust-anchors-files = [
            {
              file = "${signedZone}/trust-anchor";
              read-only = true;
            }
          ];
          forward = [
            {
              subtree = "resolver-test.example.net.";
              servers = [ "192.0.2.54" ];
              options.authoritative = true;
            }
            {
              subtree = "lan-referral.example.net.";
              servers = [ "10.254.53.1" ];
              options = {
                authoritative = true;
                dnssec = false;
              };
            }
          ];
        };
        services.dnsHealthcheck = {
          checkInterval = 1;
          failureThreshold = 2;
          successThreshold = 2;
        };

        # Mix a local health record and a slow HTTP source as in production.
        services.blocky.settings.blocking = {
          denylists = {
            ads = lib.mkForce [
              (pkgs.writeText "dns-vip-test-denylist" "blocky-healthcheck.invalid\n")
              "http://10.254.53.1:8480/ads.txt"
            ];
            fakenews = lib.mkForce [ ];
            gambling = lib.mkForce [ ];
          };
          allowlists.ads = lib.mkForce [ ];
        };

        specialisation = {
          overlap.configuration.services.dnsVip.ipv4Addresses = lib.mkForce [
            "${legacyVip}"
            "198.51.100.53"
          ];
          replacement.configuration.services.dnsVip.ipv4Addresses = lib.mkForce [ "198.51.100.53" ];
        };
      };

    client =
      { lib, ... }:
      {
        systemd.services.test-remote-write = {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${lib.getExe pkgs.python3} ${writeReceiver}";
        };

        networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = "10.254.53.1";
            prefixLength = 31;
          }
          {
            address = "10.45.0.55";
            prefixLength = 32;
          }
          {
            address = "192.0.2.54";
            prefixLength = 32;
          }
        ];

        services.bind = {
          enable = true;
          ipv4Only = true;
          listenOn = [
            "192.0.2.54"
            "10.45.0.55"
            "10.254.53.1"
          ];
          zones = {
            "dhcp.cbannister.casa" = {
              master = true;
              slaves = [ "10.254.53.0" ];
              file = pkgs.writeText "dns-vip-test-dhcp-zone" ''
                $TTL 60
                @ IN SOA ns hostmaster 42 60 60 3600 60
                @ IN NS ns
                ns IN A 10.254.53.1
              '';
            };
            "cbannister.xyz" = {
              master = true;
              file = pkgs.writeText "dns-vip-media-zone" ''
                $TTL 60
                @ IN SOA ns hostmaster 1 60 60 3600 60
                @ IN NS ns
                ns IN A 10.45.0.55
                silo IN A 10.45.0.11
                plex IN CNAME silo
              '';
            };
            "resolver-test.example.net" = {
              master = true;
              file = "${signedZone}/zone";
            };
            "lan-referral.example.net" = {
              master = true;
              file = pkgs.writeText "dns-vip-test-lan-zone" ''
                $TTL 60
                @ IN SOA ns hostmaster 1 60 60 3600 60
                @ IN NS ns
                ns IN A 10.254.53.1
                blocked IN A 10.254.53.1
              '';
            };
          };
        };

        services.bird = {
          enable = true;
          config = ''
            router id 10.254.53.1;
            protocol device {}
            protocol kernel {
              ipv4 { import none; export all; };
            }
            protocol bgp dns {
              local as 65001;
              neighbor 10.254.53.0 as 65110;
              ipv4 { import all; export none; };
            }
          '';
        };
      };
  };

  testScript = ''
    start_all()
    dns.wait_for_unit("dns-healthcheck.service")
    client.wait_for_unit("bird.service")
    client.wait_for_unit("bind.service")
    dns.succeed("ip route add 192.0.2.54/32 via 10.254.53.1")
    booted_system = dns.succeed("readlink -f /run/current-system").strip()

    def query(address, tcp=False):
        transport = "+tcp" if tcp else "+notcp +ignore"
        return f"dig @{address} gateway.cbannister.casa A +short +tries=1 +time=2 {transport}"

    def check_vip(address):
        dns.succeed(f"ip -4 -o address show dev dnsvip | grep -F 'inet {address}/32 '")
        client.wait_until_succeeds(f"ip -4 route show {address}/32 | grep -F 'via 10.254.53.0'")
        for tcp in [False, True]:
            client.wait_until_succeeds(f"test \"$({query(address, tcp)})\" = 10.254.254.1")

    def legacy_packets():
        return int(dns.succeed(
            "nft -j list chain inet legacy-dns-vip input | "
            "${pkgs.jq}/bin/jq '[.nftables[] | .rule? | .expr[]? | .counter? | select(. != null) | .packets] | add'"
        ))

    def collect_monitoring():
        dns.succeed("systemctl start dns-monitoring.service")
        return dns.succeed("${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:9100/metrics").splitlines()

    with subtest("Local filtering works before a remote list is available"):
        client.wait_for_unit("test-remote-write.service")
        client.wait_for_open_port(8480)
        # The first attempt at boot may predate the client's network.
        dns.succeed("systemctl restart blocky.service")
        client.wait_for_file("/run/list-requested")
        dns.wait_until_succeeds("test \"$(dig @127.0.53.20 blocky-healthcheck.invalid A +short)\" = 0.0.0.0", timeout=20)
        check_vip("${legacyVip}")
        client.succeed("touch /run/list-ready")
        cached_ad = "test \"$(dig @127.0.53.20 downloaded-ad.invalid A +short)\" = 0.0.0.0"
        dns.wait_until_succeeds(cached_ad)
        client.succeed("rm /run/list-ready /run/list-requested")
        dns.succeed("systemctl restart blocky.service")
        client.wait_for_file("/run/list-requested")
        dns.wait_until_succeeds(cached_ad, timeout=20)
        client.succeed("touch /run/list-ready")
        check_vip("${legacyVip}")
        dns.succeed("dns-vip-ready --wait 30s")

    with subtest("Legacy VIP attribution records actual clients for UDP and TCP"):
        logs = "journalctl -k -o cat | grep -F 'legacy-dns-vip: '"
        for protocol in ["UDP", "TCP"]:
            dns.wait_until_succeeds(
                f"{logs} | grep -F 'SRC=10.254.53.1 DST=${legacyVip} ' | grep -F 'PROTO={protocol} ' | grep -F 'DPT=53'",
                timeout=20,
            )
        dns.fail(f"{logs} | grep -F 'gateway.cbannister.casa'")
        dns.succeed("nft list chain inet legacy-dns-vip input | grep -F 'limit rate 10/minute burst 20 packets'")
        assert legacy_packets() >= 2

    with subtest("A healthy Blocky is insufficient when dnsdist cannot reach it"):
        probe = "dig @127.0.0.1 -p 5380 blocky-healthcheck.invalid A +short +tries=1 +time=2"
        direct = "dig @127.0.53.20 blocky-healthcheck.invalid A +short +tries=1 +time=2"
        dns.succeed(f"test \"$({probe})\" = 0.0.0.0")
        dns.succeed("nft add table inet dns_test")
        dns.succeed("nft add chain inet dns_test output '{ type filter hook output priority filter; policy accept; }'")
        dns.succeed("nft add rule inet dns_test output meta skuid dnsdist ip daddr 127.0.53.20 drop")
        dns.succeed(f"test \"$({direct})\" = 0.0.0.0")
        # The previous successful query cannot mask the failed frontend path.
        dns.fail(f"test \"$({probe})\" = 0.0.0.0")
        dns.fail("dns-vip-ready")
        client.wait_until_succeeds("test -z \"$(ip -4 route show ${legacyVip}/32)\"")
        dns.succeed("nft delete table inet dns_test")
        dns.succeed("dns-vip-ready --wait 30s")
        dns.succeed(f"test \"$({probe})\" = 0.0.0.0")
        check_vip("${legacyVip}")

    with subtest("AV reaches the cluster DNS view through the resolver VIP"):
        dns.succeed("ip addr add 10.1.3.16/32 dev lo")
        dns.wait_until_succeeds("dig -b 10.1.3.16 @${legacyVip} silo.cbannister.xyz A +short +tries=1 +time=2 | grep -Fx 10.45.0.11")

    with subtest("The monitor reconciles BIRD state after a manual withdrawal and daemon restart"):
        dns.succeed("birdc disable dnsvip_direct")
        dns.wait_until_succeeds("birdc show protocols dnsvip_direct | grep -w up")
        dns.succeed("dns-vip-ready --wait 30s")
        monitor_pid = dns.succeed("systemctl show dns-healthcheck.service -p MainPID --value").strip()
        dns.succeed("systemctl restart bird.service")
        dns.succeed("dns-vip-ready --wait 30s")
        assert dns.succeed("systemctl show dns-healthcheck.service -p MainPID --value").strip() == monitor_pid
        check_vip("${legacyVip}")

    with subtest("The hardened health check runs without root and DNS metrics are node-local"):
        dns.succeed(
            "test \"$(ps -o uid= -p $(systemctl show dns-healthcheck.service -p MainPID --value) | tr -d ' ')\" -gt 0"
        )
        dns.wait_for_unit("vector.service")
        for port in [4000, 5383, 9100, 8429, 9598]:
            dns.wait_until_succeeds("${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:" + str(port) + "/metrics >/dev/null")

        for port in [4000, 5383, 9100, 8429]:
            client.fail(f"${pkgs.curl}/bin/curl --connect-timeout 2 --max-time 3 --silent http://10.254.53.0:{port}/metrics >/dev/null")

    with subtest("Node-local vmagent scrapes all DNS node exporters and writes without credentials"):
        dns.wait_for_unit("vmagent.service")
        dns.wait_until_succeeds(
            "${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:8429/api/v1/targets | "
            "${pkgs.jq}/bin/jq -e '[.data.activeTargets[] | select(.health == \"up\") | .labels.job] | sort == [\"blocky\", \"dnsdist\", \"knot-resolver\", \"node-exporter\"]'",
            timeout=60,
        )
        dns.succeed(
            "${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:8429/api/v1/targets | "
            "${pkgs.jq}/bin/jq -e '.data.activeTargets[] | select(.labels.job == \"dnsdist\") | .labels.host == \"dns\" and .labels.instance == \"10.254.53.0:5383\"'"
        )
        client.wait_until_succeeds("journalctl -u test-remote-write.service | grep -F 'POST /api/v1/write HTTP/1.1\" 204'", timeout=60)

    with subtest("Both public lookup paths use DNSSEC validation and preserve filtering"):
        # Give a local test client an address in the filtered trusted subnet.
        dns.succeed("ip addr add 10.1.2.50/32 dev lo")
        for machine, source in [(client, ""), (dns, "-b 10.1.2.50")]:
            dnssec_query = f"dig {source} @${legacyVip} +tries=1 +time=3 +dnssec"
            machine.wait_until_succeeds(
                f"{dnssec_query} valid.resolver-test.example.net A | grep 'flags:.* ad[ ;]'",
                timeout=75,
            )
            machine.succeed(
                f"{dnssec_query} bogus.resolver-test.example.net A | grep 'status: SERVFAIL'"
            )
        dns.succeed(
            "test \"$(dig -b 10.1.2.50 @${legacyVip} blocky-healthcheck.invalid A +short +tries=1 +time=2)\" = 0.0.0.0"
        )
        client.succeed(
            "dig @${legacyVip} blocky-healthcheck.invalid A +tries=1 +time=2 | grep 'status: NXDOMAIN'"
        )
        client.succeed(
            "dig @10.254.53.0 valid.resolver-test.example.net A +tries=1 +time=1 | grep 'status: REFUSED'"
        )

    with subtest("Node exporter exposes filtered probes, routes and local zone state"):
        dns.succeed("systemctl is-active dns-monitoring.timer")
        dns.wait_until_succeeds("dig @127.0.53.10 dhcp.cbannister.casa SOA +short | grep -w 42")
        metrics = collect_monitoring()
        assert 'dns_filtered_probe_success{probe="blocked"} 1' in metrics
        assert 'dns_filtered_probe_success{probe="allowed"} 1' in metrics
        assert 'dns_bgp_established 1' in metrics
        assert 'dns_bgp_vip_exported{vip="${legacyVip}"} 1' in metrics
        assert 'dns_bind_zone_up{role="primary",zone="cbannister.casa"} 1' in metrics
        assert 'dns_bind_zone_serial{role="secondary",zone="dhcp.cbannister.casa"} 42' in metrics
        expiry = next(line.split()[-1] for line in metrics if line.startswith('dns_bind_zone_expiry_timestamp_seconds{role="secondary",zone="dhcp.cbannister.casa"}'))
        assert 0 < float(expiry) - int(dns.succeed("date +%s")) <= 3600
        assert 'dns_bind_zone_up{role="secondary",zone="2.1.10.in-addr.arpa"} 0' in metrics
        # Verify that the probes reach Blocky and are attributed to their reserved source.
        dns.succeed("journalctl -u blocky.service -o cat | grep -F '\"question_name\":\"valid.resolver-test.example.net.\"' | grep -F '\"client_ip\":\"127.0.0.2\"'")

    with subtest("Blocky sees every filtered query with the actual client address"):
        dns.succeed("ip -6 addr add fd74:f571:d3bd:20::50/128 dev lo nodad")
        for source, vip in [("10.1.2.50", "${legacyVip}"), ("fd74:f571:d3bd:20::50", "fd74:f571:d3bd:53::53")]:
            dig = f"dig -b {source} @{vip} +tries=1 +time=3 +subnet=10.1.2.99/32"
            dns.succeed(f"{dig} blocky-healthcheck.invalid A +noall +answer | grep -E '[[:space:]]60[[:space:]]+IN[[:space:]]+A[[:space:]]+0[.]0[.]0[.]0$'")
            for _ in range(2):
                dns.succeed(f"test \"$({dig} attribution.resolver-test.example.net A +short)\" = 192.0.2.83")
            dns.wait_until_succeeds(
                "journalctl -u blocky.service -o cat | "
                "grep -F '\"question_name\":\"attribution.resolver-test.example.net.\"' | "
                f"grep -F '\"client_ip\":\"{source}\"' | grep -Fc '\"response_type\":\"RESOLVED\"' | grep -x 2",
                timeout=10,
            )

    with subtest("Knot rejects private Internet answers while cluster split DNS still works"):
        for rrtype in ["A", "AAAA"]:
            dns.succeed(f"dig @127.0.53.30 private.resolver-test.example.net {rrtype} +tries=1 +time=3 | grep 'status: REFUSED'")
        for machine, source in [(client, ""), (dns, "-b 10.1.2.50")]:
            machine.wait_until_succeeds(
                f"dig {source} @${legacyVip} plex.cbannister.xyz A +short +tries=1 +time=3 | grep -Fx 10.45.0.11",
                timeout=75,
            )

    with subtest("Resolver egress cannot reach a LAN authority"):
        dns.succeed(
            "test \"$(dig @10.254.53.1 blocked.lan-referral.example.net A +short +tries=1 +time=2)\" = 10.254.53.1"
        )
        dns.succeed(
            "dig @127.0.53.30 blocked.lan-referral.example.net A +tries=1 +time=5 | grep 'status: SERVFAIL'"
        )
        dns.succeed("nft list chain inet knot-resolver output | grep -E 'counter packets [1-9][0-9]*'")

    with subtest("Silent loss of Blocky's upstream returns SERVFAIL within the query budget"):
        blocky_uid = dns.succeed("id -u blocky").strip()
        dns.succeed("nft add table inet dns_test")
        dns.succeed("nft add chain inet dns_test output '{ type filter hook output priority filter; policy accept; }'")
        dns.succeed(f"nft add rule inet dns_test output meta skuid {blocky_uid} ip daddr 127.0.53.30 drop")
        # A direct query checks Blocky's deadline independently of dnsdist.
        dns.succeed("dig @127.0.53.20 valid.resolver-test.example.net A +tries=1 +time=7 +notcp +ignore | grep 'status: SERVFAIL'")
        for transport in ["+notcp +ignore", "+tcp"]:
            dns.succeed(f"dig -b 10.1.2.50 @${legacyVip} valid.resolver-test.example.net A +tries=1 +time=8 {transport} | grep 'status: SERVFAIL'")
        dns.succeed("dns-vip-ready")
        metrics = collect_monitoring()
        assert 'dns_filtered_probe_success{probe="allowed"} 0' in metrics
        assert 'dns_filtered_probe_success{probe="blocked"} 1' in metrics
        assert 'dns_bgp_vip_exported{vip="${legacyVip}"} 1' in metrics
        dns.succeed("nft delete table inet dns_test")

    with subtest("Loss of the resolver withdraws the VIP and the cache survives restart"):
        for name in ["stale", "stale-tcp", "stale-unfiltered"]:
            dns.succeed(f"test \"$(dig @127.0.53.30 {name}.resolver-test.example.net A +short +tries=1 +time=3)\" = 192.0.2.84")
        dns.succeed("systemctl stop knot-resolver.service")
        client.wait_until_succeeds("test -z \"$(ip -4 route show ${legacyVip}/32)\"")
        client.succeed("systemctl stop bind.service")
        # Simulate a silent authority outage instead of an immediate ICMP port unreachable.
        dns.succeed("nft add rule inet knot-resolver output ip daddr 192.0.2.54 drop")
        dns.succeed("systemctl start knot-resolver.service")
        dns.succeed(
            "test \"$(dig @127.0.53.30 valid.resolver-test.example.net A +short +tries=1 +time=2)\" = 192.0.2.80"
        )
        check_vip("${legacyVip}")

    with subtest("The OOB reverse zone is answered by the local BIND"):
        # Without the dnsdist routing the query would go to an upstream the
        # test network cannot reach.
        client.succeed(
            "test \"$(dig @${legacyVip} -x 10.1.254.10 +short +tries=1 +time=2)\" = pikvm.cbannister.casa."
        )

    with subtest("Expired answers survive an authority outage within the filtered and unfiltered timeouts"):
        # The test authority is offline. Wait past the 5-second TTL even on a fast restart.
        dns.succeed("sleep 6")
        for machine, source, name, transport in [
            (dns, "-b 10.1.2.50", "stale", "+notcp +ignore"),
            (dns, "-b 10.1.2.50", "stale-tcp", "+tcp"),
            (client, "", "stale-unfiltered", "+notcp +ignore"),
        ]:
            machine.succeed(f"test \"$(dig {source} @${legacyVip} {name}.resolver-test.example.net A +short +tries=1 +time=8 {transport})\" = 192.0.2.84")

    with subtest("Adding a VIP serves both addresses"):
        dns.succeed(f"{booted_system}/specialisation/overlap/bin/switch-to-configuration test")
        before = legacy_packets()
        check_vip("198.51.100.53")
        dns.succeed("dns-vip-ready")
        assert legacy_packets() == before
        check_vip("${legacyVip}")
        assert legacy_packets() > before
        metrics = collect_monitoring()
        assert 'dns_bgp_vip_exported{vip="${legacyVip}"} 1' in metrics
        assert 'dns_bgp_vip_exported{vip="198.51.100.53"} 1' in metrics

    for backend in ["bind", "blocky"]:
        with subtest(f"Stopping {backend} withdraws both VIPs and recovery needs no frontend restart"):
            dns.succeed(f"systemctl stop {backend}.service")
            for address in ["${legacyVip}", "198.51.100.53"]:
                client.wait_until_succeeds(f"test -z \"$(ip -4 route show {address}/32)\"")
            dns.succeed("systemctl is-active dnsdist.service")
            dns.succeed(f"systemctl start {backend}.service")
            check_vip("${legacyVip}")
            check_vip("198.51.100.53")

    with subtest("Restarting the frontend preserves both listeners"):
        dns.succeed("systemctl restart dnsdist.service")
        check_vip("${legacyVip}")
        check_vip("198.51.100.53")

    with subtest("Removing the old VIP leaves only the replacement"):
        dns.succeed(f"{booted_system}/specialisation/replacement/bin/switch-to-configuration test")
        check_vip("198.51.100.53")
        dns.fail("ip -4 -o address show dev dnsvip | grep -F 'inet ${legacyVip}/32 '")
        client.wait_until_succeeds('test -z "$(ip -4 route show ${legacyVip}/32)"')
        dns.fail("ss -H -lntu | grep -F '${legacyVip}:53 '")
        dns.fail("nft list table inet legacy-dns-vip")
        metrics = collect_monitoring()
        assert 'dns_bgp_vip_exported{vip="198.51.100.53"} 1' in metrics
        assert not any(line.startswith('dns_bgp_vip_exported{vip="${legacyVip}"}') for line in metrics)

    with subtest("Reapplying the replacement configuration is idempotent"):
        dns.succeed(f"{booted_system}/specialisation/replacement/bin/switch-to-configuration test")
        check_vip("198.51.100.53")
        client.succeed('test -z "$(ip -4 route show ${legacyVip}/32)"')
        dns.fail("nft list table inet legacy-dns-vip")
  '';
}
