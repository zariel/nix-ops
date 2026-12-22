{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.dnsVip;
  address = import ./resolver-address.nix;
  protectedIPv4 = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.168.0.0/16"
    "224.0.0.0/4"
    "240.0.0.0/4"
  ]
  ++ cfg.ipv4Addresses;
in
{
  config = lib.mkIf cfg.enable {
    services.knot-resolver = {
      enable = true;
      settings = {
        network.listen = [ { interface = address; } ];
        cache = {
          storage = "/var/cache/knot-resolver";
          size-max = "128M";
        };
        dnssec.enable = true;
        options = {
          serve-stale = true;
          rebinding-protection = true;
        };
        monitoring.metrics = "always";
        local-data.rules = [
          {
            name = [
              "cbannister.casa."
              "unifi."
            ];
            subtree = "nxdomain";
          }
        ];
      };
    };

    networking.nameservers = [ address ];
    services.resolved.settings.Resolve.FallbackDNS = [ ];

    # Restrict resolver-originated DNS without blocking replies to local clients.
    networking.nftables = {
      enable = true;
      # The service account exists on the target, not in the build sandbox.
      preCheckRuleset = ''
        sed -i 's/meta skuid "knot-resolver"/meta skuid 65534/g' ruleset.conf
      '';
      tables.knot-resolver = {
        family = "inet";
        content = ''
          chain output {
            type filter hook output priority filter; policy accept;
            meta skuid "knot-resolver" ct direction original ip daddr { ${lib.concatStringsSep ", " protectedIPv4} } meta l4proto { tcp, udp } th dport 53 counter reject
            meta skuid "knot-resolver" ct direction original ip6 daddr { ::/128, ::1/128, ::ffff:0:0/96, fc00::/7, fe80::/10, ff00::/8 } meta l4proto { tcp, udp } th dport 53 counter reject
          }
        '';
      };
    };

    systemd.services.knot-resolver = {
      requires = [ "nftables.service" ];
      after = [ "nftables.service" ];
      serviceConfig = {
        # Grant access to metrics without making DNS startup depend on the socket ACL.
        ExecStartPost = "-${pkgs.acl}/bin/setfacl -m g:knot-resolver:rw /run/knot-resolver/kres-api.sock";
        Slice = "dns-critical.slice";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateIPC = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        LockPersonality = true;
        RestrictAddressFamilies = "AF_UNIX AF_INET AF_INET6 AF_NETLINK";
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = "~@mount @debug @module @raw-io @reboot @swap";
        UMask = "0077";
        CacheDirectoryMode = lib.mkForce "0750";
        RuntimeDirectoryMode = lib.mkForce "0750";
        StateDirectoryMode = lib.mkForce "0750";
      };
    };
  };
}
