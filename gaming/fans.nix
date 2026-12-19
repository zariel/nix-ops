{ lib, pkgs, ... }:

let
  controllers = {
    front-fans = "Control the Meshify 3 front intake from GPU and CPU temperatures";
    rear-fans = "Control the Meshify 3 rear exhaust from GPU and CPU temperatures";
    cpu-fans = "Control the CPU cooler from package temperature";
  };
in
{
  systemd.services = lib.mapAttrs (
    name: description:
    let
      controller = "${pkgs.python3}/bin/python3 ${./fans.py} ${name}";
    in
    {
      inherit description;
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        Type = "notify";
        RuntimeDirectory = name;
        WorkingDirectory = "/run/${name}";
        ExecStart = controller;
        # Also runs on failed startup, watchdog timeout and SIGKILL.
        ExecStopPost = "${controller} restore";
        WatchdogSec = if name == "cpu-fans" then 5 else 15;
        TimeoutStartSec = 15;
        TimeoutStopSec = 5;
        Restart = "on-failure";
        RestartSec = 10;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
      };
    }
  ) controllers;

  environment.systemPackages = map (
    name:
    pkgs.writeShellApplication {
      inherit name;
      runtimeInputs = [
        pkgs.coreutils
        pkgs.systemd
      ];
      text = ''
        case "''${1-status}" in
          status) systemctl --no-pager --lines=0 status ${name}.service ;;
          auto|full)
            systemctl start ${name}.service
            if [[ $1 == full ]]; then
              touch /run/${name}/full
            else
              rm -f /run/${name}/full
            fi
            ;;
          firmware) systemctl stop ${name}.service ;;
          *) echo "usage: ${name} [status|auto|full|firmware]" >&2; exit 2 ;;
        esac
      '';
    }
  ) (builtins.attrNames controllers);
}
