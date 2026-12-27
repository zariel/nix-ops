# The wired network of the gaming PC, shared by its system and its reinstall image.
{ ... }:

let
  network = import ../lib/network.nix;
in
{
  networking = {
    nameservers = [ network.dnsVip ];
    search = [ "cbannister.casa" ];
    networkmanager.enable = false;
    useDHCP = false;
  };

  services.resolved.enable = true;

  systemd.network = {
    enable = true;
    links = {
      "10-enp6s0" = {
        matchConfig.OriginalName = "enp6s0";
        linkConfig.WakeOnLan = "off";
      };
      "10-enp7s0f0np0" = {
        matchConfig.OriginalName = "enp7s0f0np0";
        linkConfig.WakeOnLan = "off";
      };
      "10-enp7s0f1np1" = {
        matchConfig.OriginalName = "enp7s0f1np1";
        linkConfig.WakeOnLan = "off";
      };
    };
    netdevs."10-bond0" = {
      netdevConfig = {
        Name = "bond0";
        Kind = "bond";
      };
      bondConfig = {
        Mode = "active-backup";
        PrimaryReselectPolicy = "always";
        MIIMonitorSec = "1s";
      };
    };
    networks = {
      "10-bond0" = {
        matchConfig.Name = "bond0";
        networkConfig.DHCP = "no";
        address = [ "10.1.2.16/24" ];
        gateway = [ "10.1.2.1" ];
        dns = [ network.dnsVip ];
        domains = [ "cbannister.casa" ];
      };
      "10-enp7s0f0np0" = {
        matchConfig.Name = "enp7s0f0np0";
        networkConfig = {
          Bond = "bond0";
          DHCP = "no";
          PrimarySlave = true;
        };
      };
      "10-enp6s0" = {
        matchConfig.Name = "enp6s0";
        networkConfig = {
          Bond = "bond0";
          DHCP = "no";
        };
      };
    };
  };
}
