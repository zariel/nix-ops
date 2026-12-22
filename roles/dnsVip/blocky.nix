{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  cfg = config.services.dnsVip;
  resolverAddress = import ./resolver-address.nix;
  localDenylist = pkgs.writeText "blocky-local-denylist.txt" ''
    blocky-healthcheck.invalid
  '';
  localAllowlist = pkgs.writeText "blocky-local-allowlist.txt" ''
    www.thrivingautistic.org
  '';
in
{
  config = mkIf cfg.enable {
    services.blocky = {
      # Plain DNS exchanges must honor the configured timeout across retries.
      # Review this patch when updating Blocky.
      package =
        assert elem pkgs.blocky.version [
          "0.37.0"
          "0.38.0"
        ];
        pkgs.blocky.overrideAttrs (old: {
          patches = (old.patches or [ ]) ++ [
            ./files/blocky/plain-dns-timeout.patch
            ./files/blocky/1hosts-lite-escaped-domain.patch
          ];
        });
      settings = {
        ports = {
          dns = "127.0.53.20:53";
          http = "127.0.0.1:4000";
        };

        upstreams = {
          groups.default = [ "tcp+udp:${resolverAddress}:53" ];
          # Start filtering even if the startup probe cannot reach public DNS.
          init.strategy = "fast";
          # Shared budget for UDP, TCP fallback and retries, including stale replies.
          timeout = "6s";
        };

        # Knot owns DNS response caching. Blocky's list cache is independent.
        caching.maxTime = "-1s";
        ecs = {
          useAsClient = true;
          forward = false;
        };

        log = {
          level = "info";
          format = "json";
          timestamp = true;
          privacy = false;
        };

        queryLog = {
          type = "console";
          fields = [
            "clientIP"
            "clientName"
            "responseReason"
            "question"
            "duration"
          ];
        };

        prometheus = {
          enable = true;
          path = "/metrics";
        };

        blocking = {
          blockTTL = "60s";
          loading = {
            concurrency = 10;
            strategy = "fast";
            downloads = {
              timeout = "4m";
              # Fast startup loads the local lists and any cached downloads before serving.
              cachePath = "/var/cache/blocky/lists";
            };
          };

          denylists = {
            ads = [
              (toString localDenylist)
              "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro.txt"
              "https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/tif.txt"
              "https://raw.githubusercontent.com/badmojr/1Hosts/master/Lite/domains.txt"
              # AdGuard DNS Filter converted to hosts format for Blocky.
              "https://raw.githubusercontent.com/r-a-y/mobile-hosts/master/AdguardDNS.txt"
            ];
            fakenews = [
              "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-only/hosts"
            ];
            gambling = [
              "https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/gambling-only/hosts"
            ];
          };

          allowlists.ads = [
            "https://raw.githubusercontent.com/Zariel/adlists/main/allowlist.txt"
            "https://raw.githubusercontent.com/anudeepND/whitelist/master/domains/whitelist.txt"
            (toString localAllowlist)
          ];

          clientGroupsBlock.default = [
            "ads"
            "fakenews"
            "gambling"
          ];
        };
      };
    };

    # Ensure blocky starts after the blocky interface is ready
    systemd.services.blocky = {
      after = [
        "sys-subsystem-net-devices-blocky.device"
        "knot-resolver.service"
      ];
      wants = [ "knot-resolver.service" ];
      bindsTo = [ "sys-subsystem-net-devices-blocky.device" ];
      startLimitIntervalSec = mkForce 60;
      startLimitBurst = mkForce 5;
      serviceConfig = {
        CacheDirectory = "blocky";
        CacheDirectoryMode = "0700";
        PrivateIPC = true;
        ProtectProc = "invisible";
        RestrictSUIDSGID = true;
        UMask = "0077";
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStartSec = "30s";
        ExecStartPre = pkgs.writeShellScript "blocky-preflight" ''
          set -euo pipefail
          # Sanity check that the packaged binary exists before start
          test -x ${config.services.blocky.package}/bin/blocky
        '';
      };
    };
  };
}
