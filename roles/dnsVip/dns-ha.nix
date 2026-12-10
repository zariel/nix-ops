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

  healthCheckScript = pkgs.writeShellScript "dns-health-check" ''
    set -euo pipefail

    CHECK_INTERVAL=${toString cfg.checkInterval}
    FAILURE_THRESHOLD=${toString cfg.failureThreshold}
    SUCCESS_THRESHOLD=${toString cfg.successThreshold}
    DNS_TIMEOUT=${toString cfg.dnsTimeout}
    HEALTH_CHECK_PORT=${toString cfg.healthCheckPort}
    BIRD_PROTOCOL="${cfg.birdProtocolName}"

    failure_count=0
    success_count=0
    advertising=false

    log() {
      echo "$(date '+%Y-%m-%d %H:%M:%S') - $*"
    }

    check_dns_health() {
      local bind_answer
      local blocky_answer
      local resolver_answer

      # Validate the expected local-zone answer through dnsdist and Bind.
      bind_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
        @127.0.0.1 -p "$HEALTH_CHECK_PORT" gateway.cbannister.casa A \
        +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null) || return 1
      [ "$bind_answer" = "${gatewayAddress}" ] || return 1

      # Validate Blocky's filtering engine directly with a deterministic local
      # denylist entry.
      blocky_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
        @127.0.53.20 blocky-healthcheck.invalid A \
        +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null) || return 1
      [ "$blocky_answer" = "0.0.0.0" ] || return 1

      # Knot Resolver answers localhost from built-in local data during WAN outages.
      resolver_answer=$(timeout "$DNS_TIMEOUT" ${pkgs.dnsutils}/bin/dig \
        @${resolverAddress} localhost. A \
        +short +tries=1 +time="$DNS_TIMEOUT" 2>/dev/null) || return 1
      [ "$resolver_answer" = "127.0.0.1" ]
    }

    is_bird_advertising() {
      ${pkgs.bird2}/bin/birdc show protocols "$BIRD_PROTOCOL" | grep -q "up"
    }

    enable_bird_advertisement() {
      if ! is_bird_advertising; then
        log "HEALTH OK - Enabling BIRD VIP advertisements after $success_count consecutive successes"
        ${pkgs.bird2}/bin/birdc enable "$BIRD_PROTOCOL" > /dev/null 2>&1 || log "WARNING: Failed to enable BIRD IPv4 protocol"
        advertising=true
        failure_count=0
        success_count=0
      fi
    }

    disable_bird_advertisement() {
      if is_bird_advertising; then
        log "HEALTH FAILED - Disabling BIRD VIP advertisements after $failure_count consecutive failures"
        ${pkgs.bird2}/bin/birdc disable "$BIRD_PROTOCOL" > /dev/null 2>&1 || log "WARNING: Failed to disable BIRD IPv4 protocol"
        advertising=false
        failure_count=0
        success_count=0
      fi
    }

    # Initialize state - start with advertisement disabled for clean startup
    if is_bird_advertising; then
      log "Starting with BIRD advertising enabled - disabling for clean startup"
      ${pkgs.bird2}/bin/birdc disable "$BIRD_PROTOCOL" > /dev/null 2>&1 || true
      advertising=false
    else
      log "Starting with BIRD advertising disabled"
      advertising=false
    fi

    log "DNS health monitoring started (check every ''${CHECK_INTERVAL}s, fail threshold: $FAILURE_THRESHOLD, success threshold: $SUCCESS_THRESHOLD)"

    while true; do
      if check_dns_health; then
        failure_count=0

        if [ "$advertising" = false ]; then
          success_count=$((success_count + 1))
          log "Health check passed ($success_count/$SUCCESS_THRESHOLD) - Not yet advertising"

          if [ $success_count -ge $SUCCESS_THRESHOLD ]; then
            enable_bird_advertisement
          fi
        else
          success_count=0
        fi

      else
        success_count=0

        if [ "$advertising" = true ]; then
          failure_count=$((failure_count + 1))
          log "Health check FAILED ($failure_count/$FAILURE_THRESHOLD) - Still advertising"

          if [ $failure_count -ge $FAILURE_THRESHOLD ]; then
            disable_bird_advertisement
          fi
        else
          failure_count=0
        fi
      fi

      sleep $CHECK_INTERVAL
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
    systemd.services.dns-healthcheck = {
      description = "DNS Service Health Monitor with BIRD VIP Advertisement Control";

      after = [
        "network-online.target"
        "systemd-networkd.service"
        "bird.service"
        "dnsdist.service"
      ];
      wants = [
        "network-online.target"
        "bird.service"
        "dnsdist.service"
      ];
      requires = [
        "systemd-networkd.service"
        "bird.service"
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
