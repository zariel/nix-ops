# A deploy switches the running gateway to a new generation over SSH, as
# deploy-rs does, and magic rollback switches it back. Neither switch may cut
# off administration through Trusted or the out-of-band port, move the VIPs or
# renumber the WAN.
{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
  # The same files under a new store path, so a unit that names it changes without any change in behaviour.
  # The NixOS modules read the version and the main program from the package, so the wrapper
  # carries its meta over. outputsToInstall would make symlinkJoin look for outputs it does not have.
  bumped =
    name: package:
    pkgs.symlinkJoin {
      name = "${name}-bumped";
      paths = [ package ];
      inherit (package) version;
      meta = builtins.removeAttrs package.meta [ "outputsToInstall" ];
    };
in
pkgs.testers.runNixOSTest {
  name = "gateway-deploy";
  globalTimeout = 1500;
  nodes = system.nodes // {
    gateway =
      { config, lib, ... }:
      {
        imports = [ system.nodes.gateway ];
        # VLAN 3 stands in for the out-of-band network on rescue0.
        virtualisation.vlans = lib.mkForce [
          1
          2
          3
        ];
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
          # An accepting base chain with a counter: the table changes, the passed traffic does not.
          networking.nftables.tables.gateway.content = lib.mkAfter ''
            chain deploy_counted {
              type filter hook input priority 10; policy accept;
              tcp dport 65000 counter accept
            }
          '';
          # The list option merges with the production addresses on bond0.40.
          systemd.network.networks."40-vlan40".address = [ "10.1.3.200/32" ];
          # A second VIP on TRUSTED: keepalived adds it on the switch and removes it on rollback.
          services.keepalived.vrrpInstances.TRUSTED.virtualIps = [
            {
              addr = "10.1.2.254/32";
              dev = "bond0.20";
            }
          ];
          # FRR originates the probe route; the replacement keeps the production text
          # and adds one network statement to the IPv4 unicast block.
          services.frr.config = lib.mkForce (
            builtins.replaceStrings
              [ "  network 10.5.0.0/26\n" ]
              [ "  network 10.5.0.0/26\n  network 192.0.2.1/32\n" ]
              (builtins.readFile ../systems/gateway/frr.conf)
          );
          # A global parameter the production config leaves unset: a config-only change that Kea reloads.
          services.kea.dhcp4.settings.calculate-tee-times = true;
          # A .network change on wan0 must keep the lease; this settles whether networkd keeps it.
          systemd.network.networks."30-wan".networkConfig.LLMNR = false;
        };
        # A gateway whose priority is below the backup's cannot take its VIPs back from a backup that holds them,
        # so the reclaim unit must fail the switch.
        specialisation.weak-gateway.configuration = {
          services.keepalived.vrrpInstances.TRUSTED.priority = lib.mkForce 50;
          services.keepalived.vrrpInstances.SERVERS.priority = lib.mkForce 50;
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
        # Valid JSON that the NixOS module renders without complaint, but kea-dhcp4 -t refuses: this
        # reservation's address lies outside the subnet it is in. Only the pre-switch check catches it.
        specialisation.bad-kea.configuration = {
          services.kea.dhcp4.settings.subnet4 = [
            {
              id = 70;
              subnet = "10.1.5.0/24";
              interface = "bond0.60";
              pools = [ { pool = "10.1.5.200 - 10.1.5.254"; } ];
              reservations = [
                {
                  hw-address = "02:00:00:00:00:01";
                  ip-address = "10.1.6.10";
                }
              ];
            }
          ];
        };
        # The nixpkgs module writes this text unchecked, and keepalived --config-test refuses the unbalanced
        # brace, so only the pre-switch check stops the switch.
        specialisation.bad-keepalived.configuration = {
          services.keepalived.extraConfig = lib.mkAfter "vrrp_instance BAD {\n";
        };
        # The package bump: each daemon runs from a new store path with the same contents, and
        # systemd-networkd and link-configured@ gain an environment variable, so they change too.
        # FRR has no package option, and nixpkgs.overlays is read-only in these tests, so its
        # unit names the bumped copy of the same frrinit.sh directly.
        specialisation.bumped.configuration =
          let
            frr = bumped "frr" pkgs.frr;
          in
          {
            # The bump wraps the gateway's own (patched) keepalived, and replaces its package option.
            services.keepalived.package = lib.mkForce (bumped "keepalived" config.services.keepalived.package);
            services.chrony.package = bumped "chrony" pkgs.chrony;
            services.kea.package = bumped "kea" pkgs.kea;
            systemd.services.frr.serviceConfig = {
              ExecStart = lib.mkForce "${frr}/libexec/frr/frrinit.sh start";
              ExecReload = lib.mkForce "${frr}/libexec/frr/frrinit.sh reload";
            };
            systemd.services.systemd-networkd.environment.BUMPED = "1";
            systemd.services."link-configured@".environment.BUMPED = "1";
          };
        # VLAN 70 and its Kea subnet arrive in one switch. networkd creates bond0.70 only after the switch
        # activates it, so the pre-switch check must work before the interface exists. Kea starts after
        # networkd configures the new interface. The VLAN copies the 40-vlan form in network.nix; 10.1.7.0/24
        # is used by no production VLAN or subnet.
        specialisation.new-vlan.configuration = {
          systemd.network.netdevs."30-vlan70" = {
            netdevConfig = {
              Name = "bond0.70";
              Kind = "vlan";
              MTUBytes = "1500";
            };
            vlanConfig.Id = 70;
          };
          systemd.network.networks."40-vlan70" = {
            matchConfig.Name = "bond0.70";
            address = [ "10.1.7.1/24" ];
            networkConfig.ConfigureWithoutCarrier = true;
            linkConfig.RequiredForOnline = "no-carrier";
          };
          # The list option merges with the production VLAN list on bond0.
          systemd.network.networks."30-bond".vlan = [ "bond0.70" ];
          # The list options merge with the production subnets and interfaces.
          services.kea.dhcp4.settings.subnet4 = [
            {
              id = 70;
              subnet = "10.1.7.0/24";
              interface = "bond0.70";
              pools = [ { pool = "10.1.7.100 - 10.1.7.200"; } ];
            }
          ];
          services.kea.dhcp4.settings.interfaces-config.interfaces = [ "bond0.70" ];
        };
      };
    lan =
      { lib, ... }:
      {
        imports = [ system.nodes.lan ];
        virtualisation.vlans = lib.mkForce [
          1
          3
          4
        ];
        # Beefchunk's end of the out-of-band network.
        systemd.network.networks."20-oob" = {
          matchConfig.Name = "eth2";
          address = [ "10.1.254.1/24" ];
        };
      };
    backup = system.backup;
  };
  testScript = system.testScript ./gateway-deploy.py;
}
