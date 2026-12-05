{
  config,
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
        # The gateway preempts at once; the tracked check passing twice (rise 2,
        # init_fail) is what paces a flapping gateway.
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
  # Exact keepalived messages that mean a check script could not run. A check that cannot run counts as
  # passed, so gateway-vrrp-reclaim, gateway-boot-ready and the tests all read this one list.
  scriptErrorPatterns = [
    "is not executable for uid:gid"
    "Unable to set uid:gid"
    "Disabling track script"
    "Couldn't set"
    "Error exec-ing"
  ];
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
      # FRR's vty sockets are readable by the frrvty group only, and the sandbox gives the
      # script no CAP_DAC_OVERRIDE, so the script runs with that group (CAP_SETGID is granted).
      group = "frrvty";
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
    # The kernel state a router needs: the policy is loaded and forwarding is on. A boot counts as good
    # on this alone, so it does not depend on carrier or on the core being reachable.
    "keepalived/gateway-routing-state" = {
      mode = "0755";
      user = "root";
      group = "root";
      text = ''
        #!${pkgs.runtimeShell}
        ${pkgs.nftables}/bin/nft list counter inet gateway policy_loaded >/dev/null 2>&1 || exit 1
        for path in \
          /proc/sys/net/ipv4/conf/bond0.10/forwarding \
          /proc/sys/net/ipv4/conf/bond0.20/forwarding \
          /proc/sys/net/ipv4/conf/bond0.3001/forwarding \
          /proc/sys/net/ipv6/conf/all/forwarding
        do
          [ "$(${pkgs.coreutils}/bin/cat "$path")" = 1 ] || exit 1
        done
        exit 0
      '';
    };

    # Exit 0 only while this gateway can route and reach the core: the routing state holds and the BGP
    # session to the core is established. The VIPs follow the routing path to the core, so a gateway
    # with no BGP session to it hands them to the backup.
    "keepalived/gateway-can-route" = {
      mode = "0755";
      user = "root";
      group = "root";
      text = ''
        #!${pkgs.runtimeShell}
        /etc/keepalived/gateway-routing-state || exit 1
        ${pkgs.frr}/bin/vtysh -c 'show bgp neighbors 10.254.0.1' 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q 'BGP state = Established' || exit 1
        exit 0
      '';
    };

    # keepalived reads the module's rendered file from a stable path, so a
    # SIGHUP reload picks up configuration changes.
    "keepalived/keepalived.conf".source = moduleConf;

    # One fixed string per line, read by gateway-vrrp-reclaim, gateway-boot-ready and the gateway tests.
    "keepalived/script-error-patterns" = {
      mode = "0644";
      text = lib.concatStringsSep "\n" scriptErrorPatterns + "\n";
    };
  };

  # The build cannot run keepalived against the gateway's check script and VRRP
  # state, so this checks the new configuration with the new keepalived before
  # anything is activated.
  system.preSwitchChecks.gateway-keepalived = ''
    ${config.services.keepalived.package}/bin/keepalived --config-test -f "$1/etc/keepalived/keepalived.conf"
  '';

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
    # A configuration-only change reloads keepalived (SIGHUP); any other unit
    # change restarts it, which drops both VIPs until they are preempted back.
    # gateway-vrrp-reclaim makes that VIP hand-back a deploy check.
    reloadTriggers = [ moduleConf ];
    # A unit change becomes one restart after activation, instead of a stop before activation and a
    # start afterwards, which would leave the gateway without VIPs for the whole activation.
    stopIfChanged = false;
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

  # Checks that the gateway holds both VIPs again after any keepalived change
  # that restarts it. It checks the immediate preemption, it does not cause it:
  # keepalived is neither stopped, restarted nor signalled from here.
  systemd.services.gateway-vrrp-reclaim = {
    description = "The gateway holds both VIPs again after keepalived was reloaded or restarted";
    wantedBy = [ "multi-user.target" ];
    wants = [ "keepalived.service" ];
    after = [ "keepalived.service" ];
    # Re-runs the check after any activation that changed keepalived's unit or
    # configuration.
    restartTriggers = [
      moduleConf
      config.systemd.units."keepalived.service".text
    ];
    restartIfChanged = true;
    stopIfChanged = false;
    path = [
      pkgs.coreutils
      pkgs.iproute2
      pkgs.gnugrep
      config.systemd.package
    ];
    script = ''
      # A disabled track script leaves the VIPs where they are, so it is rejected at deploy time here
      # and at boot by gateway-boot-ready, instead of failing over at runtime to a backup that has no WAN.
      invocation=$(systemctl show -p InvocationID --value keepalived.service)
      if [ -n "$invocation" ] && journalctl _SYSTEMD_INVOCATION_ID="$invocation" --no-pager | grep -qFf /etc/keepalived/script-error-patterns; then
        echo "keepalived disabled its check script; refusing to count the gateway as ready" >&2
        exit 1
      fi

      can_route=0
      for _ in $(seq 30); do
        if /etc/keepalived/gateway-can-route; then
          can_route=1
          break
        fi
        sleep 1
      done
      if [ "$can_route" = 0 ]; then
        echo "gateway cannot route; not waiting for the VIPs" >&2
        exit 0
      fi

      has_vip() {
        ip -4 addr show dev "$1" | grep -qF "$2"
      }
      for _ in $(seq 30); do
        if has_vip bond0.20 10.1.2.1/24 && has_vip bond0.10 10.1.1.1/24; then
          exit 0
        fi
        sleep 1
      done
      has_vip bond0.20 10.1.2.1/24 || echo "VIP 10.1.2.1/24 is missing from bond0.20" >&2
      has_vip bond0.10 10.1.1.1/24 || echo "VIP 10.1.1.1/24 is missing from bond0.10" >&2
      exit 1
    '';
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = 90;
    };
  };
}
