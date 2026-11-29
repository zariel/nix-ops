{
  lib,
  options,
  pkgs,
  ...
}:
let
  ready = map (interface: "link-configured@${interface}.service") [
    "bond0.10"
    "bond0.20"
    "bond0.3001"
  ];

  instance =
    {
      interface,
      id,
      node,
      peer,
      vip,
    }:
    {
      inherit interface;
      state = "BACKUP";
      virtualRouterId = id;
      priority = 200;
      unicastSrcIp = node;
      unicastPeers = [ peer ];
      virtualIps = [
        {
          addr = vip;
          dev = interface;
        }
      ];
      trackInterfaces = [ "bond0.3001" ];
      trackScripts = [ "gateway_can_route" ];
      extraConfig = ''
        version 2
        advert_int 1
        # The backup has no WAN, so a recovered primary reclaims the VIP once
        # networkd, nftables and BGP have had time to come up.
        preempt_delay 180
        check_unicast_src
        unicast_fault_no_peer
      '';
    };

  # The nixpkgs module renders its configuration into a store file and names it
  # after `-f` in its ExecStart. Reusing that file keeps the rendered text owned
  # by the module instead of copying it here.
  moduleKeepalivedUnit =
    (lib.findFirst
      (
        definition:
        lib.hasSuffix "services/networking/keepalived/default.nix" (toString definition.file)
        && builtins.isAttrs definition.value
        && definition.value ? keepalived
      )
      (throw "nixpkgs keepalived module definition not found")
      options.systemd.services.definitionsWithLocations
    ).value.keepalived;
  moduleExecStart = moduleKeepalivedUnit.serviceConfig.ExecStart;
  moduleConfPlain = builtins.head (
    builtins.match ".* -f ([^ ]+) .*" (builtins.unsafeDiscardStringContext moduleExecStart)
  );
  # The context is returned to the plain path so the file stays a build
  # dependency of the system, even though the unit now names /etc instead.
  moduleConf = builtins.appendContext moduleConfPlain (builtins.getContext moduleExecStart);
  etcConfPath = "/etc/keepalived/keepalived.conf";
in
{
  services.keepalived = {
    enable = true;
    # keepalived exits 0 when a script cannot run, which counts as a passed check;
    # the patch makes it a failure.
    package = pkgs.keepalived.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ../../packages/keepalived-script-failure.patch ];
    });
    enableScriptSecurity = true;
    extraGlobalDefs = "dynamic_interfaces";
    vrrpScripts.gateway_can_route = {
      # The VIPs are held only while the policy is loaded and forwarding is on,
      # so a gateway that cannot route hands its VIPs to the backup. init_fail
      # keeps a newly started instance in FAULT until the script has passed.
      script = "/etc/keepalived/gateway-can-route";
      interval = 1;
      timeout = 2;
      fall = 2;
      rise = 2;
      weight = 0;
      user = "root";
      extraConfig = "init_fail";
    };
    vrrpInstances = {
      TRUSTED = instance {
        interface = "bond0.20";
        id = 20;
        node = "10.1.2.5";
        peer = "10.1.2.6";
        vip = "10.1.2.1/24";
      };
      SERVERS = instance {
        interface = "bond0.10";
        id = 10;
        node = "10.1.1.5";
        peer = "10.1.1.6";
        vip = "10.1.1.1/24";
      };
    };
    # Asymmetric paths would break conntrack if the VIPs were owned by
    # different gateways, so the gateway VIPs fail over together.
    extraConfig = ''
      vrrp_sync_group GATEWAY {
        group {
          TRUSTED
          SERVERS
        }
      }
    '';
  };

  environment.etc = {
    "keepalived/gateway-can-route" = {
      mode = "0755";
      user = "root";
      group = "root";
      text = ''
        #!${pkgs.runtimeShell}
        # Exit 0 only while this gateway can route: the nftables policy is
        # loaded, and IPv4 forwarding on both client VLANs and IPv6 forwarding
        # are enabled.
        ${pkgs.nftables}/bin/nft list counter inet gateway policy_loaded >/dev/null 2>&1 || exit 1
        for path in \
          /proc/sys/net/ipv4/conf/bond0.10/forwarding \
          /proc/sys/net/ipv4/conf/bond0.20/forwarding \
          /proc/sys/net/ipv6/conf/all/forwarding
        do
          [ "$(${pkgs.coreutils}/bin/cat "$path")" = 1 ] || exit 1
        done
        exit 0
      '';
    };

    # keepalived reads the module's rendered file from a stable path, so a
    # SIGHUP reload picks up configuration changes.
    "keepalived/keepalived.conf".source = moduleConf;
  };

  # keepalived is started by multi-user.target. Its ordering waits for the
  # links, so the module's boot-delay timer is not needed.
  systemd.timers.keepalived-boot-delay.enable = false;

  # keepalived starts after its interfaces are configured. link-configured@ is
  # not bound to networkd, so a networkd restart leaves keepalived running.
  # keepalived stops before nftables, so the VIPs are released before the guard
  # is put in at shutdown.
  systemd.services.keepalived = {
    wantedBy = [ "multi-user.target" ];
    wants = ready ++ [ "nftables.service" ];
    after = ready ++ [ "nftables.service" ];
    # A restart drops both VIPs to the WAN-less backup for the preempt delay.
    reloadIfChanged = true;
    # The unit text no longer carries the configuration's store path, so a
    # changed configuration must still change the unit; with reloadIfChanged a
    # changed unit is reloaded, not restarted.
    restartTriggers = [ moduleConf ];
    # The module's Restart and RestartSec are restated with the backoff policy.
    startLimitIntervalSec = 0;
    serviceConfig = {
      # Reads the stable path so that a HUP reload applies a changed config.
      ExecStart = lib.mkForce (
        builtins.replaceStrings [ moduleConfPlain ] [ etcConfPath ] moduleExecStart
      );
      Restart = "always";
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
}
