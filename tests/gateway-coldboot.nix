# A gateway that boots with no LAN carrier still starts its services and
# converges when carrier appears, and a shutdown hands the VIPs to the backup.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-coldboot";
  globalTimeout = 900;
  nodes = system.nodes // {
    gateway =
      { ... }:
      {
        imports = [
          system.nodes.gateway
          system.fastPreempt
        ];
        # The test activates the running configuration, so the node needs the switch script.
        system.switch.enable = true;
      };
    backup = system.backup;
  };
  testScript = system.testScript ./gateway-coldboot.py;
}
