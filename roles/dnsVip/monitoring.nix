{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.dnsVip;
  monitor = cfg.monitoring;
  metricDir = "/run/dns-monitoring";
  zones =
    lib.mapAttrs' (
      _: zone: lib.nameValuePair zone.name (if zone.master then "primary" else "secondary")
    ) config.services.bind.zones
    // monitor.extraZones;
in
{
  options.services.dnsVip.monitoring = {
    allowedProbeName = lib.mkOption {
      type = lib.types.str;
      default = "example.com.";
      description = "Public A record expected to resolve through the filtered client path.";
    };
    extraZones = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.enum [
          "primary"
          "secondary"
        ]
      );
      default = { };
      description = "Roles of additional local BIND zones declared outside services.bind.zones.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.prometheus.exporters.node.extraFlags = [
      "--collector.textfile.directory=${metricDir}"
    ];

    systemd.timers.dns-monitoring = lib.mkIf config.services.prometheus.exporters.node.enable {
      description = "Collect DNS node diagnostics";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "15s";
        OnUnitInactiveSec = "60s";
        AccuracySec = "1s";
      };
    };

    systemd.services.dns-monitoring = lib.mkIf config.services.prometheus.exporters.node.enable {
      description = "Collect DNS node diagnostics for node_exporter";
      path = [
        pkgs.bind
        pkgs.dnsutils
        pkgs.gawk
      ]
      ++ lib.optional config.services.bird.enable config.services.bird.package;
      serviceConfig = {
        Type = "oneshot";
        User = "named";
        SupplementaryGroups = lib.optional config.services.bird.enable "bird";
        CapabilityBoundingSet = "";
        RuntimeDirectory = "dns-monitoring";
        RuntimeDirectoryPreserve = "yes";
        TimeoutStartSec = "60s";
        UMask = "0022";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
        IPAddressDeny = "any";
        IPAddressAllow = "localhost";
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
        ];
      };

      script = ''
        set -euo pipefail
        export LC_ALL=C

        tmp=$(mktemp "${metricDir}/dns.XXXXXX")
        trap 'rm -f "$tmp"' EXIT
        {
          echo '# TYPE dns_filtered_probe_success gauge'
          # The probe uses the ordinary trusted-client rules via a reserved
          # loopback source, including the fail-closed Blocky availability rule.
          blocked=0
          if answer=$(timeout 3 dig -b 127.0.0.2 @127.0.0.1 -p ${toString config.services.dnsHealthcheck.healthCheckPort} blocky-healthcheck.invalid. A +short +tries=1 +time=2) &&
             [ "$answer" = "0.0.0.0" ]; then
            blocked=1
          fi
          echo "dns_filtered_probe_success{probe=\"blocked\"} $blocked"

          allowed=0
          if answer=$(timeout 10 dig -b 127.0.0.2 @127.0.0.1 -p ${toString config.services.dnsHealthcheck.healthCheckPort} ${lib.escapeShellArg monitor.allowedProbeName} A +noall +answer +comments +tries=1 +time=8) &&
             grep -q 'status: NOERROR,' <<< "$answer" &&
             awk '$4 == "A" { if ($5 == "0.0.0.0") blocked=1; else found=1 } END { exit !found || blocked }' <<< "$answer"; then
            allowed=1
          fi
          echo "dns_filtered_probe_success{probe=\"allowed\"} $allowed"

          ${lib.optionalString config.services.bird.enable ''
            echo '# TYPE dns_bgp_established gauge'
            echo '# TYPE dns_bgp_vip_exported gauge'
            established=0
            routes=""
            if protocols=$(timeout 2 birdc show protocols dnsvip_bgp) &&
               grep -qw Established <<< "$protocols"; then
              established=1
              routes=$(timeout 2 birdc show route export dnsvip_bgp) || routes=""
            fi
            echo "dns_bgp_established $established"
            ${lib.concatMapStringsSep "\n" (vip: ''
              exported=0
              if awk -v prefix=${lib.escapeShellArg "${vip}/32"} '$1 == prefix { found=1 } END { exit !found }' <<< "$routes"; then
                exported=1
              fi
              echo "dns_bgp_vip_exported{vip=\"${vip}\"} $exported"
            '') cfg.ipv4Addresses}
          ''}

          echo '# TYPE dns_bind_zone_up gauge'
          echo '# TYPE dns_bind_zone_serial gauge'
          echo '# TYPE dns_bind_zone_expiry_timestamp_seconds gauge'
          check_zone() {
            local zone=$1 role=$2 labels serial answer up=0 expires=0 status expiry
            labels="zone=\"$zone\",role=\"$role\""
            if answer=$(timeout 2 dig @127.0.53.10 "$zone" SOA +norecurse +noall +answer +comments +tries=1 +time=1) &&
               grep -q 'status: NOERROR,' <<< "$answer" &&
               grep -Eq 'flags:.*[[:space:]]aa[[:space:];]' <<< "$answer"; then
              serial=$(awk '$4 == "SOA" && $7 ~ /^[0-9]+$/ { print $7; exit }' <<< "$answer")
              if [ -n "$serial" ]; then
                up=1
                echo "dns_bind_zone_serial{$labels} $serial"
              fi
            fi
            echo "dns_bind_zone_up{$labels} $up"
            if [ "$role" = secondary ]; then
              if [ "$up" = 1 ] && status=$(timeout 2 rndc -k /etc/bind/rndc.key zonestatus "$zone"); then
                expiry=$(sed -n 's/^expires: //p' <<< "$status")
                if [ -n "$expiry" ]; then
                  expires=$(date -d "$expiry" +%s) || expires=0
                fi
              fi
              echo "dns_bind_zone_expiry_timestamp_seconds{$labels} $expires"
            fi
          }
          ${lib.concatStringsSep "\n" (
            lib.mapAttrsToList (zone: role: "check_zone ${lib.escapeShellArg zone} ${role}") zones
          )}

          echo '# TYPE dns_monitoring_last_run_timestamp_seconds gauge'
          echo "dns_monitoring_last_run_timestamp_seconds $(date +%s)"
        } > "$tmp"

        chmod 0644 "$tmp"
        mv -f "$tmp" "${metricDir}/dns.prom"
      '';
    };
  };
}
