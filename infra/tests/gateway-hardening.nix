{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-hardening";
  globalTimeout = 360;
  nodes = system.nodes // {
    lan = { ... }: {
      imports = [ system.nodes.lan ];
      systemd.network.networks."10-loopback".address = [ "10.254.53.0/32" ];
      services.frr.config = pkgs.lib.mkAfter ''
        router bgp 65001
         address-family ipv4 unicast
          network 10.254.53.0/32
         exit-address-family
        exit
      '';
      environment.systemPackages = [ pkgs.dnsutils ];
      services.bind = {
        enable = true;
        listenOn = [ "10.254.53.0" ];
        directory = "/var/lib/bind";
        extraConfig = ''
          key "gateway-ddns" { algorithm hmac-sha256; secret "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="; };
          zone "vpn.cbannister.casa" {
            type primary;
            file "vpn.zone";
            update-policy { grant gateway-ddns name vpn.cbannister.casa. A; };
          };
        '';
        checkConfig = false;
      };
      systemd.services.bind.preStart = ''
        echo "@ 300 IN SOA ns.example. root.example. ( 1 300 60 86400 60 )" > /var/lib/bind/vpn.zone
        echo "@ 300 IN NS ns.example." >> /var/lib/bind/vpn.zone
      '';
    };
    # The test reads the exact files the pre-switch check validates.
    gateway = { config, ... }: {
      imports = [ system.nodes.gateway ];
      environment.etc."gateway-preswitch-check".source = config.system.preSwitchChecksScript;
    };
  };
  testScript = system.testScript ./gateway-hardening.py;
}
