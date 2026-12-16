{ pkgs }:

let
  writeReceiver = pkgs.writeText "dns-test-remote-write.py" ''
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class Receiver(BaseHTTPRequestHandler):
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

    HTTPServer(("0.0.0.0", 8480), Receiver).serve_forever()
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

        services.dnsVip = {
          enable = true;
          ipv4Addresses = [ "192.0.2.53" ];
          nodeIp = "10.254.53.0";
          bgpPeerIp = "10.254.53.1";
        };
        services.vmagent.remoteWrite.url = "http://10.254.53.1:8480/api/v1/write";
        services.prometheus.exporters.node.enable = true;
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

        # Keep the filtering health check while making the VM independent of
        # external blocklist downloads.
        services.blocky.settings.blocking = {
          denylists = {
            ads = lib.mkForce [
              (pkgs.writeText "dns-vip-test-denylist" "blocky-healthcheck.invalid\n")
            ];
            fakenews = lib.mkForce [ ];
            gambling = lib.mkForce [ ];
          };
          allowlists.ads = lib.mkForce [ ];
        };

        specialisation = {
          overlap.configuration.services.dnsVip.ipv4Addresses = lib.mkForce [
            "192.0.2.53"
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
            "cbannister.xyz" = {
              master = true;
              file = pkgs.writeText "dns-vip-media-zone" ''
                $TTL 60
                @ IN SOA ns hostmaster 1 60 60 3600 60
                @ IN NS ns
                ns IN A 10.45.0.55
                silo IN A 10.45.0.11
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

    with subtest("Initial VIP remains usable"):
        check_vip("192.0.2.53")

    with subtest("AV reaches the cluster DNS view through the resolver VIP"):
        dns.succeed("ip route add 10.45.0.55/32 via 10.254.53.1")
        dns.succeed("ip addr add 10.1.3.16/32 dev lo")
        dns.wait_until_succeeds("dig -b 10.1.3.16 @192.0.2.53 silo.cbannister.xyz A +short +tries=1 +time=2 | grep -Fx 10.45.0.11")

    with subtest("The hardened health check runs without root and metrics remain accessible"):
        dns.succeed(
            "test \"$(ps -o uid= -p $(systemctl show dns-healthcheck.service -p MainPID --value) | tr -d ' ')\" -gt 0"
        )
        dns.wait_for_unit("vector.service")
        client.wait_until_succeeds("${pkgs.curl}/bin/curl --interface 10.254.53.1 --fail --silent http://10.254.53.0:5383/metrics >/dev/null")
        for port in [4000, 9598]:
            dns.wait_until_succeeds("${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:" + str(port) + "/metrics >/dev/null")

    with subtest("Node-local vmagent scrapes all DNS node exporters and writes without credentials"):
        dns.wait_for_unit("vmagent.service")
        dns.wait_until_succeeds(
            "${pkgs.curl}/bin/curl --fail --silent http://127.0.0.1:8429/api/v1/targets | "
            "${pkgs.jq}/bin/jq -e '[.data.activeTargets[] | select(.health == \"up\") | .labels.job] | sort == [\"blocky\", \"dnsdist\", \"knot-resolver\", \"node-exporter\"]'",
            timeout=60,
        )
        client.wait_until_succeeds("journalctl -u test-remote-write.service | grep -F 'POST /api/v1/write HTTP/1.1\" 204'", timeout=60)

    with subtest("Both public lookup paths use DNSSEC validation and preserve filtering"):
        # Give a local test client an address in the filtered trusted subnet.
        dns.succeed("ip addr add 10.1.2.50/32 dev lo")
        for machine, source in [(client, ""), (dns, "-b 10.1.2.50")]:
            dnssec_query = f"dig {source} @192.0.2.53 +tries=1 +time=3 +dnssec"
            machine.wait_until_succeeds(
                f"{dnssec_query} valid.resolver-test.example.net A | grep 'flags:.* ad[ ;]'",
                timeout=75,
            )
            machine.succeed(
                f"{dnssec_query} bogus.resolver-test.example.net A | grep 'status: SERVFAIL'"
            )
        dns.succeed(
            "test \"$(dig -b 10.1.2.50 @192.0.2.53 blocky-healthcheck.invalid A +short +tries=1 +time=2)\" = 0.0.0.0"
        )
        client.succeed(
            "dig @192.0.2.53 blocky-healthcheck.invalid A +tries=1 +time=2 | grep 'status: NXDOMAIN'"
        )
        client.succeed(
            "dig @10.254.53.0 valid.resolver-test.example.net A +tries=1 +time=1 | grep 'status: REFUSED'"
        )

    with subtest("Resolver egress cannot reach a LAN authority"):
        dns.succeed(
            "test \"$(dig @10.254.53.1 blocked.lan-referral.example.net A +short +tries=1 +time=2)\" = 10.254.53.1"
        )
        dns.succeed(
            "dig @127.0.53.30 blocked.lan-referral.example.net A +tries=1 +time=5 | grep 'status: SERVFAIL'"
        )
        dns.succeed("nft list chain inet knot-resolver output | grep -E 'counter packets [1-9][0-9]*'")

    with subtest("Loss of the resolver withdraws the VIP and the cache survives restart"):
        dns.succeed("systemctl stop knot-resolver.service")
        client.wait_until_succeeds("test -z \"$(ip -4 route show 192.0.2.53/32)\"")
        client.succeed("systemctl stop bind.service")
        dns.succeed("systemctl start knot-resolver.service")
        dns.succeed(
            "test \"$(dig @127.0.53.30 valid.resolver-test.example.net A +short +tries=1 +time=2)\" = 192.0.2.80"
        )
        check_vip("192.0.2.53")

    with subtest("The OOB reverse zone is answered by the local BIND"):
        # Without the dnsdist routing the query would go to an upstream the
        # test network cannot reach.
        client.succeed(
            "test \"$(dig @192.0.2.53 -x 10.1.254.10 +short +tries=1 +time=2)\" = pikvm.cbannister.casa."
        )

    with subtest("Adding a VIP serves both addresses"):
        dns.succeed(f"{booted_system}/specialisation/overlap/bin/switch-to-configuration test")
        check_vip("192.0.2.53")
        check_vip("198.51.100.53")

    with subtest("Node failure withdraws every VIP and recovery restores them"):
        dns.succeed("systemctl stop bind.service")
        for address in ["192.0.2.53", "198.51.100.53"]:
            client.wait_until_succeeds(f"test -z \"$(ip -4 route show {address}/32)\"")
        dns.succeed("systemctl start bind.service dnsdist.service")
        check_vip("192.0.2.53")
        check_vip("198.51.100.53")

    with subtest("Restarting the frontend preserves both listeners"):
        dns.succeed("systemctl restart dnsdist.service")
        check_vip("192.0.2.53")
        check_vip("198.51.100.53")

    with subtest("Removing the old VIP leaves only the replacement"):
        dns.succeed(f"{booted_system}/specialisation/replacement/bin/switch-to-configuration test")
        check_vip("198.51.100.53")
        dns.fail("ip -4 -o address show dev dnsvip | grep -F 'inet 192.0.2.53/32 '")
        client.wait_until_succeeds('test -z "$(ip -4 route show 192.0.2.53/32)"')
        dns.fail("ss -H -lntu | grep -F '192.0.2.53:53 '")

    with subtest("Reapplying the replacement configuration is idempotent"):
        dns.succeed(f"{booted_system}/specialisation/replacement/bin/switch-to-configuration test")
        check_vip("198.51.100.53")
        client.succeed('test -z "$(ip -4 route show 192.0.2.53/32)"')
  '';
}
