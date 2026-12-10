{ config, lib, ... }:

let
  cfg = config.services.dnsVip;
  writeHost = "metrics-write.cbannister.xyz";
in
{
  config = lib.mkIf cfg.enable {
    # The internal gateway is reachable even while this node is losing DNS.
    networking.hosts."10.45.0.10" = [ writeHost ];

    services.vmagent = {
      enable = true;
      remoteWrite = {
        url = lib.mkDefault "https://${writeHost}/api/v1/write";
        basicAuthUsername = "dns-metrics-writer";
        basicAuthPasswordFile = lib.mkDefault "/etc/vmagent/knot-remote-write-password";
      };
      extraArgs = [
        "-httpListenAddr=127.0.0.1:8429"
        "-remoteWrite.forcePromProto"
        "-remoteWrite.maxDiskUsagePerURL=256MiB"
      ];
      prometheusConfig.scrape_configs = [
        {
          job_name = "knot-resolver";
          scrape_interval = "30s";
          metrics_path = "/metrics/prometheus";
          static_configs = [
            {
              targets = [ "${cfg.nodeIp}:53" ];
              labels = {
                __unix_socket__ = "/run/knot-resolver/kres-api.sock";
                host = config.networking.hostName;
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
      unitConfig.ConditionPathExists = config.services.vmagent.remoteWrite.basicAuthPasswordFile;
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
