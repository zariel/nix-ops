# When the firewall or sops fails, or forwarding is off, the gateway keeps the
# WAN closed, hands its VIPs to the backup and stays administrable, and it
# recovers by itself once the fault clears.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-failclosed";
  globalTimeout = 1800;
  nodes = system.nodes // {
    gateway =
      { lib, ... }:
      {
        imports = [
          system.nodes.gateway
          system.fastPreempt
        ];
        # VLAN 3 stands in for the out-of-band network on rescue0.
        virtualisation.vlans = lib.mkForce [
          1
          2
          3
        ];
        systemd.network.links."10-rescue0".matchConfig = lib.mkForce { OriginalName = "eth3"; };
      };
    isp =
      { ... }:
      {
        imports = [ system.nodes.isp ];
        environment.systemPackages = [ pkgs.tcpdump ];
      };
    lan =
      { lib, ... }:
      {
        imports = [ system.nodes.lan ];
        virtualisation.vlans = lib.mkForce [
          1
          3
        ];
        # Beefchunk's end of the out-of-band network.
        systemd.network.networks."20-oob" = {
          matchConfig.Name = "eth2";
          address = [ "10.1.254.1/24" ];
        };
      };
    backup = system.backup;
  };
  testScript = builtins.readFile ./gateway-failclosed.py;
}
