# A deploy switches the running gateway to a new generation over SSH, as
# deploy-rs does, and magic rollback switches it back. Neither switch may cut
# off administration through Trusted or the out-of-band port, move the VIPs or
# renumber the WAN.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-deploy";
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
        # The next generation changes what a routine deploy touches.
        specialisation.next.configuration = {
          networking.nftables.tables.deploy_probe = {
            family = "inet";
            content = ''
              chain probe {
                type filter hook input priority 10; policy accept;
              }
            '';
          };
          systemd.network.netdevs."40-probe".netdevConfig = {
            Name = "probe0";
            Kind = "dummy";
          };
          systemd.network.networks."40-probe" = {
            matchConfig.Name = "probe0";
            address = [ "192.0.2.1/32" ];
          };
          services.keepalived.extraConfig = lib.mkAfter "# next generation\n";
          services.openssh.settings.ClientAliveInterval = 30;
        };
        # The rule passes nft's parser but the kernel refuses it: a set cannot take
        # more elements than its size. Only the pre-switch check can catch it, so the
        # build-time check is off for this specialisation.
        specialisation.bad-firewall.configuration = {
          networking.nftables.checkRuleset = false;
          networking.nftables.tables.gateway.content = lib.mkAfter ''
            set overfull {
              type ipv4_addr;
              size 1;
              elements = { 192.0.2.1, 192.0.2.2 }
            }
          '';
        };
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
  testScript = builtins.readFile ./gateway-deploy.py;
}
