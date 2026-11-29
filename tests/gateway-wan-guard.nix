# The packet filter guard gates wan0: when it fails to load, wan0 must never come
# up, and the gateway must stay administrable through Trusted and the
# out-of-band port.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-wan-guard";
  globalTimeout = 600;
  nodes = system.nodes // {
    gateway =
      { lib, ... }:
      {
        imports = [ system.nodes.gateway ];
        # VLAN 3 stands in for the out-of-band network on rescue0.
        virtualisation.vlans = lib.mkForce [
          1
          2
          3
        ];
        systemd.network.links."10-rescue0".matchConfig = lib.mkForce { OriginalName = "eth3"; };
        # A guard that cannot load must keep wan0 down.
        systemd.services.gateway-guard.serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/false";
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
  };
  testScript = builtins.readFile ./gateway-wan-guard.py;
}
