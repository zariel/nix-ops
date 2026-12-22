{ config, lib, ... }:

let
  cfg = config.services.dnsVip;
  host = config.networking.hostName;
  # Preserve the instance labels used by the central scrapes and dashboards.
  scrapeExporter = job: target: labels: {
    job_name = job;
    static_configs = [
      {
        targets = [ target ];
        inherit labels;
      }
    ];
  };
in
{
  config = lib.mkIf cfg.enable {
    services.prometheus.exporters.node.listenAddress = "127.0.0.1";

    services.vmagent = {
      enable = true;
      # The source-restricted VMAuth VIP remains reachable during DNS outages.
      remoteWrite.url = lib.mkDefault "http://10.45.0.26:8427/api/v1/write";
      extraArgs = [
        "-httpListenAddr=127.0.0.1:8429"
        "-remoteWrite.forcePromProto"
        "-remoteWrite.maxDiskUsagePerURL=256MiB"
      ];
      prometheusConfig.global.scrape_interval = "30s";
      prometheusConfig.scrape_configs = [
        (scrapeExporter "blocky" "127.0.0.1:4000" {
          inherit host;
          instance = "${cfg.nodeIp}:4000";
        })
        (scrapeExporter "dnsdist" "127.0.0.1:5383" {
          inherit host;
          instance = "${cfg.nodeIp}:5383";
        })
        (scrapeExporter "node-exporter" "127.0.0.1:9100" {
          instance = "${lib.replaceStrings [ "dns-" ] [ "dns" ] host}.cbannister.casa:9100";
        })
        {
          job_name = "knot-resolver";
          metrics_path = "/metrics/prometheus";
          static_configs = [
            {
              targets = [ "${cfg.nodeIp}:53" ];
              labels = {
                __unix_socket__ = "/run/knot-resolver/kres-api.sock";
                inherit host;
              };
            }
          ];
          metric_relabel_configs = [
            {
              source_labels = [ "__name__" ];
              regex = "resolver_.*";
              action = "keep";
            }
          ];
        }
      ];
    };

    systemd.services.vmagent = {
      after = [ "knot-resolver.service" ];
      wants = [ "knot-resolver.service" ];
      serviceConfig = {
        SupplementaryGroups = [ "knot-resolver" ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        SystemCallArchitectures = "native";
        UMask = "0077";
      };
    };
  };
}
