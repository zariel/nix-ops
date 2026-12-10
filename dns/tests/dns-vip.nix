{ pkgs }:

let
  signedZone = pkgs.runCommand "dns-vip-test-zone" { nativeBuildInputs = [ pkgs.bind ]; } ''
    mkdir -p "$out"
    origin=unbound-test.example.net.
    cat > zone <<'EOF'
    $TTL 60
    @ IN SOA ns hostmaster 1 60 60 3600 60
    @ IN NS ns
    ns IN A 192.0.2.53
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
        imports = [ ../../roles/dnsVip ];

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
        services.unbound.settings = {
          server.trust-anchor-file = "${signedZone}/trust-anchor";
          auth-zone = {
            name = "unbound-test.example.net.";
            zonefile = "${signedZone}/zone";
            for-downstream = false;
          };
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
        networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
          {
            address = "10.254.53.1";
            prefixLength = 31;
          }
        ];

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

    with subtest("Both public lookup paths use DNSSEC validation and preserve filtering"):
        # Give a local test client an address in the filtered trusted subnet.
        dns.succeed("ip addr add 10.1.2.50/32 dev lo")
        for machine, source in [(client, ""), (dns, "-b 10.1.2.50")]:
            dnssec_query = f"dig {source} @192.0.2.53 +tries=1 +time=3 +dnssec"
            machine.wait_until_succeeds(
                f"{dnssec_query} valid.unbound-test.example.net A | grep 'flags:.* ad[ ;]'",
                timeout=75,
            )
            machine.succeed(
                f"{dnssec_query} bogus.unbound-test.example.net A | grep 'status: SERVFAIL'"
            )
        dns.succeed(
            "test \"$(dig -b 10.1.2.50 @192.0.2.53 blocky-healthcheck.invalid A +short +tries=1 +time=2)\" = 0.0.0.0"
        )
        client.succeed(
            "dig @192.0.2.53 blocky-healthcheck.invalid A +tries=1 +time=2 | grep 'status: NXDOMAIN'"
        )
        client.fail("dig @10.254.53.0 localhost. A +tries=1 +time=1")

    with subtest("Loss of the local resolver withdraws the VIP"):
        dns.succeed("systemctl stop unbound.service")
        client.wait_until_succeeds("test -z \"$(ip -4 route show 192.0.2.53/32)\"")
        dns.succeed("systemctl start unbound.service")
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
