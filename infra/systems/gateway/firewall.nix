{
  config,
  lib,
  pkgs,
  ...
}:
let
  addresses = (import ../../../roles/gateway-services/settings.nix).addresses;
  policy = import ./firewall-policy.nix { inherit lib; };
  inherit (policy) zones;
  renderRule = import ./firewall-rule.nix { inherit lib; };
  interfaces = names: "{ " + lib.concatMapStringsSep ", " (n: ''"${n}"'') names + " }";
  flows =
    lib.concatMap
      (
        family:
        lib.concatLists (
          lib.mapAttrsToList (
            source: sourcePolicy:
            lib.mapAttrsToList (destination: rules: {
              inherit
                family
                source
                destination
                rules
                ;
              chain = "${family}_${source}_${destination}";
            }) sourcePolicy.to
          ) policy.${family}
        )
      )
      [
        "ipv4"
        "ipv6"
      ];
  sets =
    definitions:
    lib.concatStringsSep "\n" (
      lib.mapAttrsToList (name: definition: ''
        set ${name} {
          type ${definition.type}; flags ${lib.concatStringsSep ", " definition.flags};
          elements = { ${
            lib.concatMapStringsSep ", " (
              value:
              if builtins.isAttrs value then "${toString value.from}-${toString value.to}" else toString value
            ) definition.elements
          } }
        }
      '') definitions
    );
  chains = lib.concatMapStringsSep "\n" (flow: ''
    chain ${flow.chain} {
      ${lib.concatMapStringsSep "\n" (renderRule flow.family) flow.rules}
      ${lib.optionalString (flow.source == "wan") ''
        ct state new limit rate 6/minute burst 10 packets log prefix "gateway-wan-drop: " level warn
      ''}
      counter drop
    }
  '') flows;
  dispatch =
    hook:
    lib.concatMapStringsSep "\n" (
      flow:
      lib.optionalString
        (
          if hook == "input" then
            flow.destination == "local"
          else if hook == "output" then
            flow.source == "local"
          else
            flow.source != "local" && flow.destination != "local"
        )
        (
          "meta nfproto ${flow.family} "
          + lib.optionalString (flow.source != "local") "iifname ${interfaces zones.${flow.source}} "
          +
            lib.optionalString (flow.destination != "local")
              "oifname ${interfaces zones.${flow.destination}} "
          + "jump ${flow.chain}"
        )
    ) flows;
  # Only the interfaces that Kea serves may receive DHCPv4 requests.
  dhcpInterfaces = config.services.kea.dhcp4.settings.interfaces-config.interfaces or [ ];
  # Shared by the units that load the packet filter.
  filterUnitSandbox = (import ./sandbox.nix) // {
    CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_NETLINK"
    ];
    MemoryMax = "256M";
    TasksMax = 64;
  };
  # Fail-closed table for when no policy is loaded. The guard blocks all WAN traffic
  # except the DHCP client (and, when wan-ipv6.nix enables it, the WAN IPv6 client and
  # discovery traffic). Input admits only local, management SSH, BGP, VRRP, DHCP and
  # ICMP traffic, and forwarding is dropped.
  guard = pkgs.writeTextFile {
    name = "nftables-guard";
    text = ''
      #! ${pkgs.nftables}/bin/nft -f
      table inet gateway {
        comment "fail-closed guard: policy not loaded"
        chain input {
          type filter hook input priority filter; policy drop;
          iifname "lo" accept
          iifname "wan0" meta nfproto ipv4 udp sport 67 udp dport 68 accept
          ${lib.optionalString (import ./wan-ipv6.nix) ''
            iifname "wan0" meta nfproto ipv6 udp sport 547 udp dport 546 accept
            iifname "wan0" meta l4proto ipv6-icmp icmpv6 type { nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } accept
          ''}
          iifname "wan0" drop
          ct state invalid drop
          ct state established,related accept
          meta l4proto { icmp, ipv6-icmp } accept
          iifname "vrf-oob" meta nfproto ipv4 tcp dport 22 accept
          iifname ${interfaces (zones.lan ++ zones.trusted)} tcp dport 22 accept
          iifname "bond0.3001" ip saddr 10.254.0.1 tcp dport 179 accept
          iifname "bond0.10" ip saddr { ${lib.concatStringsSep ", " policy.katlPeers} } tcp dport 179 accept
          iifname { "bond0.10", "bond0.20" } meta l4proto 112 accept
          ${lib.optionalString (
            dhcpInterfaces != [ ]
          ) "iifname ${interfaces dhcpInterfaces} udp dport 67 accept"}
        }
        chain forward {
          type filter hook forward priority filter; policy drop;
        }
        chain output {
          type filter hook output priority filter; policy accept;
          oifname "wan0" meta nfproto ipv4 udp sport 68 udp dport 67 accept
          ${lib.optionalString (import ./wan-ipv6.nix) ''
            oifname "wan0" meta nfproto ipv6 udp sport 546 udp dport 547 accept
            oifname "wan0" meta l4proto ipv6-icmp icmpv6 type { nd-router-solicit, nd-neighbor-solicit, nd-neighbor-advert } accept
          ''}
          oifname "wan0" drop
        }
      }
    '';
    checkPhase = lib.optionalString config.networking.nftables.checkRuleset ''
      cp $out ruleset.conf
      export NIX_REDIRECTS=${
        lib.escapeShellArg (
          lib.concatStringsSep ":" (
            lib.mapAttrsToList (n: v: "${n}=${v}") config.networking.nftables.checkRulesetRedirects
          )
        )
      }
      LD_PRELOAD="${pkgs.buildPackages.libredirect}/lib/libredirect.so ${pkgs.buildPackages.lklWithFirewall.lib}/lib/liblkl-hijack.so" \
        ${pkgs.buildPackages.nftables}/bin/nft --check --file ruleset.conf
    '';
  };
  installGuard = pkgs.writeShellScript "nftables-install-guard" ''
    ${pkgs.nftables}/bin/nft list table inet gateway >/dev/null 2>&1 || ${pkgs.nftables}/bin/nft -f ${guard}
  '';
  replaceWithGuard = pkgs.writeTextFile {
    name = "nftables-stop";
    executable = true;
    text = ''
      #! ${pkgs.nftables}/bin/nft -f
      table inet gateway
      delete table inet gateway
      ${config.networking.nftables.extraDeletions}
      include "${guard}"
    '';
  };
  rulesetCheck = pkgs.writeShellApplication {
    name = "gateway-ruleset-check";
    runtimeInputs = [
      pkgs.nftables
      pkgs.gnused
      pkgs.coreutils
    ];
    text = ''
      tmp=$(mktemp -d)
      trap 'rm -rf "$tmp"' EXIT
      for file in "$@"; do
        # The previous generation's deletions file is absent at check time.
        sed 's|include "/run/nftables/deletions.nft"||' "$file" > "$tmp/ruleset.nft"
        if ! nft --check --file "$tmp/ruleset.nft" 2>"$tmp/error"; then
          echo "gateway ruleset check failed: $file" >&2
          cat "$tmp/error" >&2
          exit 1
        fi
      done
    '';
  };
  # The module keeps the rules file private. Extract it from the command that loads it.
  loadRules = builtins.elemAt config.systemd.services.nftables.serviceConfig.ExecStart 1;
  rulesetFile = lib.removePrefix "${lib.getExe pkgs.nftables} -f " (toString loadRules);
in
{
  assertions = [
    {
      assertion = lib.all (
        flow:
        flow.source != flow.destination
        && builtins.elem flow.source (builtins.attrNames zones ++ [ "local" ])
        && builtins.elem flow.destination (builtins.attrNames zones ++ [ "local" ])
        && flow.rules != [ ]
      ) flows;
      message = "Gateway firewall policies must name distinct known zones and contain rules; omit denied pairs.";
    }
    {
      assertion = builtins.match "${builtins.storeDir}/[^/ ]+-nftables-rules" rulesetFile != null;
      message = "Cannot identify the nftables rules file in ExecStart for the gateway pre-switch check.";
    }
  ];
  boot.kernelModules = [ "nf_conntrack_tftp" ];
  # Loaded once, early, so wan0 can only be raised behind the guard. installGuard
  # loads the guard only when the table is absent, so a running policy is never
  # replaced. Stopping the unit must leave the table in place, so there is no ExecStop.
  systemd.services.gateway-guard = {
    description = "Load the fail-closed packet filter guard before any link is raised";
    wantedBy = [ "sysinit.target" ];
    before = [
      "nftables.service"
      "network-pre.target"
    ];
    wants = [ "network-pre.target" ];
    after = [ "systemd-modules-load.service" ];
    unitConfig = {
      DefaultDependencies = false;
      StartLimitIntervalSec = 0;
    };
    restartIfChanged = false;
    serviceConfig = filterUnitSandbox // {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = installGuard;
      Restart = "on-failure";
      RestartSec = "2s";
    };
  };
  systemd.services.nftables.unitConfig.StartLimitIntervalSec = 0;
  systemd.services.nftables.serviceConfig = filterUnitSandbox // {
    # Backstop for gateway-guard, which normally loads the guard first. installGuard
    # loads the guard only when no table exists, so an existing policy or guard is
    # never replaced here. It must stay the first ExecStartPre so that a later failing
    # ExecStartPre still leaves the guard in place.
    ExecStartPre = [ installGuard ];
    # Stopping replaces the policy with the guard in one transaction and never
    # leaves the table empty.
    ExecStop = lib.mkForce [ replaceWithGuard ];
    Restart = "on-failure";
    RestartSec = "5s";
    RestartSteps = 4;
    RestartMaxDelaySec = "60s";
  };
  # Callable by operators and tests.
  environment.systemPackages = [ rulesetCheck ];
  # Runs from the new generation's switch script before anything is activated. Each
  # ruleset is loaded into the running kernel with --check, which catches rules the
  # target kernel cannot accept and that the build-time check (in an in-process kernel)
  # cannot see.
  system.preSwitchChecks.gateway-ruleset = ''
    ${rulesetCheck}/bin/gateway-ruleset-check ${rulesetFile} ${guard}
  '';
  networking.firewall.enable = false;
  networking.nftables = {
    # The build sandbox has no host user database; runtime resolves the service UID.
    preCheckRuleset = lib.optionalString (config.users.users ? matchbox) ''
      sed -i 's/skuid "matchbox"/skuid 0/g' ruleset.conf
    '';
    enable = true;
    flushRuleset = false;
    tables.gateway = {
      family = "inet";
      content =
        builtins.readFile ./geoip-cn-ru.nft
        + sets policy.addressSets
        + sets policy.portSets
        + chains
        + ''
          ct helper tftp {
            type "tftp" protocol udp;
            l3proto ip;
          }
          # Sentinel: the guard omits this counter, so its presence shows the policy is loaded.
          counter policy_loaded { }
          chain helpers {
            type filter hook prerouting priority mangle; policy accept;
            iifname { "bond0.10", "bond0.20", "bond0.100", "bond0.3001", "wg01" } meta nfproto ipv4 udp dport 69 ct helper set "tftp"
          }
          chain input {
            type filter hook input priority filter; policy drop;
            iifname "lo" accept
            # Lease bootstrap must work before a default route exists for source validation.
            iifname "wan0" meta nfproto ipv4 udp sport 67 udp dport 68 accept
            ${lib.optionalString (import ./wan-ipv6.nix) ''
              iifname "wan0" meta nfproto ipv6 udp sport 547 udp dport 546 accept
            ''}
            # Loose source validation permits asymmetric routing but rejects unroutable WAN sources.
            iifname "wan0" meta nfproto ipv4 fib saddr oif missing counter drop
            iifname "wan0" ip6 saddr != :: fib saddr oif missing counter drop
            ct state invalid drop
            ct state established,related accept
            # The OOB port is in no zone. Input from a VRF member is seen on the VRF
            # device, so this admits SSH arriving on rescue0 and nothing else.
            iifname "vrf-oob" meta nfproto ipv4 tcp dport 22 accept
            ${dispatch "input"}
          }
          chain forward {
            type filter hook forward priority filter; policy drop;
            iifname "wan0" meta nfproto ipv4 fib saddr oif missing counter drop
            iifname "wan0" ip6 saddr != :: fib saddr oif missing counter drop
            ct state invalid drop
            ct state established,related accept
            # A zone includes all its interfaces, including WireGuard -> trusted.
            # Hosts on the ISP segment must not relay through the WAN address.
            ${lib.concatStringsSep "\n" (
              lib.mapAttrsToList (_: ifs: "iifname ${interfaces ifs} oifname ${interfaces ifs} accept") (
                removeAttrs zones [ "wan" ]
              )
            )}
            ${dispatch "forward"}
          }
          chain output {
            type filter hook output priority filter; policy drop;
            ${lib.optionalString (config.users.users ? matchbox) ''
              # Matchbox serves inbound requests and may only send tracked replies.
              meta skuid "matchbox" ct state established,related accept
              meta skuid "matchbox" counter drop
            ''}
            oifname "lo" accept
            # Packets leaving through a VRF also pass this hook a second time,
            # untracked, with the VRF device as their output interface. The pass
            # on rescue0 itself is still filtered below, so only replies leave.
            oifname "vrf-oob" accept
            # FRR queries from every interface address. Only the VRRP owner queries
            # Trusted; membership reports still leave from the permanent address.
            oifname "bond0.20" ip saddr != 10.1.2.1 igmp type membership-query counter drop
            ct state invalid drop
            ct state established,related accept
            # DHCP replies and router advertisements bypass per-zone output rules.
            oifname "wan0" meta nfproto ipv4 udp sport 68 udp dport 67 accept
            oifname "wan0" meta nfproto ipv6 udp sport 546 udp dport 547 accept
            ${lib.optionalString (
              dhcpInterfaces != [ ]
            ) "oifname ${interfaces dhcpInterfaces} udp sport 67 udp dport 68 accept"}
            oifname { "bond0.20", "br40" } meta l4proto ipv6-icmp accept
            # Kernel log collector is routed through transit, not the servers VLAN.
            oifname "bond0.3001" ip daddr 10.45.0.2 tcp dport 6001 accept
            ${dispatch "output"}
          }
          chain mss {
            type filter hook forward priority mangle; policy accept;
            tcp flags & (syn | rst) == syn tcp option maxseg size set rt mtu
          }
          chain prerouting {
            type nat hook prerouting priority dstnat; policy accept;
            iifname { "bond0.20", "br40", "wg01" } ip daddr != @dns_vips meta l4proto { tcp, udp } th dport 53 counter dnat ip to 10.254.253.53
            # Management NTP interception applies to VLAN 100.
            iifname { "bond0.100", "bond0.10", "bond0.20", "br40", "bond0.50", "bond0.60", "wg01" } ip daddr != @ntp_servers udp dport 123 counter dnat ip to ${addresses.ntp}
            iifname "wan0" tcp dport 50413 counter dnat ip to 10.45.0.24:50413
          }
          chain postrouting {
            type nat hook postrouting priority srcnat; policy accept;
            oifname "wan0" meta nfproto ipv4 counter masquerade
          }
        '';
    };
  };
}
