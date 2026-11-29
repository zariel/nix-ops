# The gateway boots without its WAN NIC, which is hot-plugged later, so the WAN's
# late arrival, re-binding and outage must not disturb anything else.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-lifecycle";
  globalTimeout = 1800;
  nodes = system.nodes // {
    gateway =
      { lib, ... }:
      {
        imports = [
          system.nodes.gateway
          system.fastPreempt
        ];
        # The test activates the running configuration, so the node needs the switch script.
        system.switch.enable = true;
        # Only the LAN NIC exists at boot; the test hot-plugs the WAN NIC later.
        virtualisation.vlans = lib.mkForce [ 1 ];
        # The hot-plugged NIC is matched by its fixed MAC, since its kernel name is not known in advance.
        systemd.network.links."10-wan0".matchConfig = lib.mkOverride 40 {
          MACAddress = "52:54:00:12:ff:01";
        };
        # The q35 root bus cannot hot-plug, so the VM carries an empty root port for the WAN NIC.
        virtualisation.qemu.options = [ "-device pcie-root-port,id=hotplug0,chassis=9,slot=9" ];
      };
  };
  testScript = system.testScript ./gateway-lifecycle.py;
}
