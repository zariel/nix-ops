{
  config,
  lib,
  ...
}:

with lib;

let
  cfg = config.services.dnsVip;
in
{
  config = mkIf cfg.enable {
    systemd.services.bird.serviceConfig = {
      NoNewPrivileges = true;
      PrivateIPC = true;
      ProtectSystem = mkForce "strict";
      ProtectClock = true;
      ProtectHostname = true;
      ProtectKernelLogs = true;
      ProtectKernelModules = true;
      ProtectProc = "invisible";
      LockPersonality = true;
      RestrictAddressFamilies = "AF_UNIX AF_INET AF_INET6 AF_NETLINK";
      RestrictNamespaces = true;
      RestrictRealtime = true;
      RestrictSUIDSGID = true;
      SystemCallArchitectures = "native";
      # The health check connects to BIRD's group-accessible control socket.
      UMask = "0007";
    };

    services.bird = {
      config = ''
        router id ${cfg.nodeIp};

        protocol device {
          scan time 10;
        }

        protocol direct dnsvip_direct {
          disabled;
          interface "dnsvip";
          ipv4;
        }

        protocol kernel {
          ipv4 {
            import none;
            export all;
          };
        }

        protocol bgp dnsvip_bgp {
          local as ${toString cfg.bgpLocalAs};
          neighbor ${cfg.bgpPeerIp} as ${toString cfg.bgpPeerAs};
          hold time 15;
          keepalive time 5;

          ipv4 {
            import none;
            export where source = RTS_DEVICE;
          };
        }
      '';
    };
  };
}
