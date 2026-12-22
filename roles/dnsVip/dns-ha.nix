{
  config,
  pkgs,
  lib,
  ...
}:

with lib;

let
  cfg = config.services.dnsHealthcheck;
  gatewayAddress = import ./gateway-address.nix;
  resolverAddress = import ./resolver-address.nix;
  birdc = getExe' config.services.bird.package "birdc";

  healthCheckProbe = pkgs.writeShellScript "dns-health-probe" ''
    set -euo pipefail

    DNS_TIMEOUT=${toString cfg.dnsTimeout}
    HEALTH_CHECK_PORT=${toString cfg.healthCheckPort}

    # Validate the expected local-zone answer through dnsdist and Bind.
    bind_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
      @127.0.0.1 -p "$HEALTH_CHECK_PORT" gateway.cbannister.casa A \
      +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null)
    [ "$bind_answer" = "${gatewayAddress}" ]

    # Exercise the uncached filtering path through dnsdist and Blocky.
    blocky_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
      @127.0.0.1 -p "$HEALTH_CHECK_PORT" blocky-healthcheck.invalid A \
      +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null)
    [ "$blocky_answer" = "0.0.0.0" ]

    # Knot Resolver answers localhost from built-in local data during WAN outages.
    resolver_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
      @${resolverAddress} localhost. A \
      +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null)
    [ "$resolver_answer" = "127.0.0.1" ]
  '';

  # Confirm current local DNS readiness and the actual BGP exports after a
  # deployment, including when dns-healthcheck was already running.
  readinessCheck = pkgs.writeShellScriptBin "dns-vip-ready" ''
    set -euo pipefail

    if [ "$#" -eq 2 ] && [ "$1" = "--wait" ]; then
      exec ${pkgs.coreutils}/bin/timeout "$2" ${pkgs.bash}/bin/bash -c 'until "$1"; do sleep 2; done' -- "$0"
    elif [ "$#" -ne 0 ]; then
      echo "Usage: dns-vip-ready [--wait DURATION]" >&2
      exit 2
    fi

    ${healthCheckProbe}
    ${birdc} show protocols dnsvip_bgp | grep -qw Established
    routes=$(${birdc} show route export dnsvip_bgp)
    ${concatMapStringsSep "\n" (address: ''
      grep -Fq '${address}/32 ' <<< "$routes"
    '') config.services.dnsVip.ipv4Addresses}
  '';

  healthCheckScript = pkgs.writeShellScript "dns-health-check" ''
    set -euo pipefail

    CHECK_INTERVAL=${toString cfg.checkInterval}
    FAILURE_THRESHOLD=${toString cfg.failureThreshold}
    SUCCESS_THRESHOLD=${toString cfg.successThreshold}
    BIRDC=${birdc}
    BIRD_PROTOCOL=${escapeShellArg cfg.birdProtocolName}

    failure_count=0
    success_count=0

    log() {
      echo "$(date '+%Y-%m-%d %H:%M:%S') - $*"
    }

    get_bird_state() {
      local protocols
      protocols=$(timeout 2 "$BIRDC" show protocols "$BIRD_PROTOCOL" 2>/dev/null) || return 1
      ${pkgs.gawk}/bin/awk -v protocol="$BIRD_PROTOCOL" '
        $1 == protocol && $2 == "Direct" && ($4 == "up" || $4 == "down") { state = $4 }
        END {
          if (!state) exit 1
          print state
        }
      ' <<< "$protocols"
    }

    change_bird_advertisement() {
      local action=$1 response

      if ! response=$(timeout 2 "$BIRDC" "$action" "$BIRD_PROTOCOL" 2>&1); then
        log "WARNING - Failed to $action BIRD protocol $BIRD_PROTOCOL ($response)"
      fi
    }

    log "DNS health monitoring started (check every ''${CHECK_INTERVAL}s, fail threshold: $FAILURE_THRESHOLD, success threshold: $SUCCESS_THRESHOLD)"

    while true; do
      # Read the protocol state again on every iteration, including after failed
      # commands and BIRD restarts. Keep probing DNS while BIRD is unreachable.
      if ! bird_state=$(get_bird_state); then
        bird_state=unknown
        log "WARNING - Cannot read state of BIRD direct protocol $BIRD_PROTOCOL"
      fi

      if ${healthCheckProbe}; then
        failure_count=0

        if [ "$bird_state" = up ]; then
          success_count=0
        else
          success_count=$((success_count + 1))

          if [ "$bird_state" = down ] && [ "$success_count" -ge "$SUCCESS_THRESHOLD" ]; then
            log "HEALTH OK - Enabling BIRD VIP advertisements after $success_count consecutive successes"
            change_bird_advertisement enable
          fi
        fi

      else
        success_count=0

        if [ "$bird_state" = down ]; then
          failure_count=0
        else
          failure_count=$((failure_count + 1))

          if [ "$bird_state" = up ] && [ "$failure_count" -ge "$FAILURE_THRESHOLD" ]; then
            log "HEALTH FAILED - Disabling BIRD VIP advertisements after $failure_count consecutive failures"
            change_bird_advertisement disable
          fi
        fi
      fi

      sleep "$CHECK_INTERVAL"
    done
  '';

in
{
  options.services.dnsHealthcheck = {
    enable = mkEnableOption "DNS health check with BIRD VIP advertisement control";

    nodeIp = mkOption {
      type = types.str;
      description = "Node IP address (used for BIRD router-id)";
      example = "10.254.53.0";
    };

    healthCheckPort = mkOption {
      type = types.int;
      default = 5380;
      description = "Port for dnsdist health check listener on localhost";
    };

    birdProtocolName = mkOption {
      type = types.str;
      default = "dnsvip_direct";
      description = "Name of BIRD direct protocol to control for IPv4 advertisement";
    };

    checkInterval = mkOption {
      type = types.int;
      default = 5;
      description = "Seconds between health checks";
    };

    failureThreshold = mkOption {
      type = types.int;
      default = 3;
      description = "Consecutive failures before disabling VIP advertisements";
    };

    successThreshold = mkOption {
      type = types.int;
      default = 2;
      description = "Consecutive successes before enabling VIP advertisements";
    };

    dnsTimeout = mkOption {
      type = types.int;
      default = 2;
      description = "DNS query timeout in seconds";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ readinessCheck ];

    systemd.services.dns-healthcheck = {
      description = "DNS Service Health Monitor with BIRD VIP Advertisement Control";

      after = [
        "network-online.target"
        "systemd-networkd.service"
        "bird.service"
        "dnsdist.service"
      ];
      # Keep monitoring local DNS across restarts of BIRD and networkd.
      wants = [
        "network-online.target"
        "systemd-networkd.service"
        "bird.service"
        "dnsdist.service"
      ];
      wantedBy = [ "multi-user.target" ];

      serviceConfig = {
        Type = "simple";
        Restart = "always";
        RestartSec = "10s";
        DynamicUser = true;
        SupplementaryGroups = [ "bird" ];
        CapabilityBoundingSet = "";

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
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = "~@mount @debug @module @raw-io @reboot @swap";
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";

        StandardOutput = "journal";
        StandardError = "journal";
        SyslogIdentifier = "dns-healthcheck";

        MemoryMax = "50M";
        TasksMax = 10;
      };

      script = toString healthCheckScript;
    };
  };
}
