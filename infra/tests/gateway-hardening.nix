{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
  ntsServer = "sth1.nts.netnod.se";
  ntsTls = pkgs.runCommand "fake-nts-tls" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 36500 \
      -subj /CN=${ntsServer} -addext subjectAltName=DNS:${ntsServer} \
      -keyout $out/key.pem -out $out/cert.pem
  '';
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
      security.pki.certificateFiles = [ "${ntsTls}/cert.pem" ];
    };
    # Stands in for the public resolver and one of the gateway's NTS servers, which
    # like the real one hands out NTP on port 4123.
    isp = { ... }: {
      imports = [ system.nodes.isp ];
      networking.interfaces.lo.ipv4.addresses = [
        {
          address = "1.1.1.1";
          prefixLength = 32;
        }
      ];
      services.dnsmasq.settings = {
        listen-address = "1.1.1.1";
        no-resolv = true;
        address = "/${ntsServer}/198.18.0.1";
      };
      services.chrony = {
        enable = true;
        servers = [ ];
        extraConfig = ''
          local stratum 1
          allow 198.18.0.0/24
          port 4123
          ntsserverkey ${ntsTls}/key.pem
          ntsservercert ${ntsTls}/cert.pem
        '';
      };
    };
  };
  testScript = system.testScript ./gateway-hardening.py;
}
