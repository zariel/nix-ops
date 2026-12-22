{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  network = import ../../lib/network.nix;
  cfg = config.services.dnsVip;
in
{
  imports = [
    ./bind.nix
    ./blocky.nix
    ./knot-resolver.nix
    ./vmagent.nix
    ./monitoring.nix
    ./dnsdist.nix
    ./bird.nix
    ./dns-ha.nix
  ];

  options.services.dnsVip = {
    enable = mkEnableOption "DNS VIP anycast service";

    ipv4Addresses = mkOption {
      type = types.nonEmptyListOf types.str;
      default = [
        network.dnsVip
        network.legacyDnsVip
      ];
      example = [
        "192.0.2.53"
        "198.51.100.53"
      ];
      description = ''
        IPv4 VIP addresses, without prefix lengths. Each address is assigned
        to dnsvip as a /32, served by dnsdist, and advertised through BGP
        while the node is healthy.
      '';
    };

    nodeIp = mkOption {
      type = types.str;
      description = "Node IP address (used for BIRD router-id and health check identification)";
      example = "10.254.53.0";
    };

    bgpPeerIp = mkOption {
      type = types.str;
      description = "IPv4 address of the directly connected upstream BGP peer";
      example = "10.254.53.1";
    };

    bgpLocalAs = mkOption {
      type = types.ints.between 1 4294967294;
      default = 65110;
      description = "BGP autonomous system number used by the DNS nodes";
    };

    bgpPeerAs = mkOption {
      type = types.ints.between 1 4294967294;
      default = 65001;
      description = "BGP autonomous system number used by the upstream peer";
    };

    kubernetesDomains = mkOption {
      type = types.nonEmptyListOf types.str;
      default = [
        "cbannister.xyz"
        "rociobolanos.com"
      ];
      description = ''
        DNS zones routed to the Kubernetes authoritative DNS server. The first
        zone is also used to health-check the Kubernetes DNS backend.
      '';
    };
  };

  config = mkIf cfg.enable {
    # Temporary client attribution during the IPv4 VIP migration. Log only
    # packet headers and leave all filtering and DNS routing decisions intact.
    networking.nftables.tables.legacy-dns-vip = mkIf (elem network.legacyDnsVip cfg.ipv4Addresses) {
      family = "inet";
      content = ''
        chain input {
          type filter hook input priority filter; policy accept;
          ip daddr ${network.legacyDnsVip} meta l4proto { tcp, udp } th dport 53 counter limit rate 10/minute burst 20 packets log prefix "legacy-dns-vip: " level info
        }
      '';
    };

    # Trust the gateway in case the two clocks disagree, and prefer it
    # whenever it is selectable. Beefchunk is available for fallback.
    services.chrony.servers = [
      "${(import ../gateway-services/settings.nix).addresses.ntp} prefer trust"
      network.beefchunkNtp
    ];

    # Configure VIP dummy interfaces
    systemd.network = {
      enable = true;

      netdevs."10-dnsvip" = {
        netdevConfig = {
          Kind = "dummy";
          Name = "dnsvip";
        };
      };

      networks."20-dnsvip" = {
        matchConfig.Name = "dnsvip";
        networkConfig.ConfigureWithoutCarrier = true;
        address = map (address: "${address}/32") cfg.ipv4Addresses ++ [ "fd74:f571:d3bd:53::53/128" ];
      };

      # Bind dummy interface
      netdevs."11-bind" = {
        netdevConfig = {
          Kind = "dummy";
          Name = "bind";
        };
      };

      networks."21-bind" = {
        matchConfig.Name = "bind";
        networkConfig.ConfigureWithoutCarrier = true;
        address = [ "127.0.53.10/32" ];
      };

      # Blocky dummy interface
      netdevs."12-blocky" = {
        netdevConfig = {
          Kind = "dummy";
          Name = "blocky";
        };
      };

      networks."22-blocky" = {
        matchConfig.Name = "blocky";
        networkConfig.ConfigureWithoutCarrier = true;
        address = [ "127.0.53.20/32" ];
      };
    };

    # Enable all DNS services
    services.dnsdist.enable = true;
    services.bind.enable = true;
    services.blocky.enable = true;
    services.bird.enable = true;

    systemd.slices."dns-critical" = {
      description = "Critical DNS serving path";
      sliceConfig = {
        CPUWeight = 200;
        IOWeight = 200;
      };
    };

    systemd.services = {
      bind.serviceConfig.Slice = "dns-critical.slice";
      bird.serviceConfig.Slice = "dns-critical.slice";
      blocky.serviceConfig.Slice = "dns-critical.slice";
      dns-healthcheck.serviceConfig.Slice = "dns-critical.slice";
      dnsdist.serviceConfig.Slice = "dns-critical.slice";
    };

    # Pass nodeIp to health check service
    services.dnsHealthcheck = {
      enable = true;
      nodeIp = cfg.nodeIp;
    };

    # DNS-specific packages
    environment.systemPackages = with pkgs; [
      doggo
    ];
  };
}
