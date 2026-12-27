{ lib, pkgs, ... }:

let
  controllers = {
    front-fans = "Control the Meshify 3 front intake from GPU and CPU temperatures";
    rear-fans = "Control the Meshify 3 rear exhaust from GPU and CPU temperatures";
    cpu-fans = "Control the CPU cooler from package temperature";
  };
  names = builtins.attrNames controllers;
  targets = lib.concatMapStringsSep "|" (lib.removeSuffix "-fans") names;
in
{
  systemd.services = lib.mapAttrs (
    name: description:
    let
      controller = "${pkgs.python3}/bin/python3 -I ${./fans.py} ${name}";
    in
    {
      inherit description;
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-modules-load.service" ];
      serviceConfig = {
        Type = "notify";
        RuntimeDirectory = name;
        RuntimeDirectoryMode = "0700";
        WorkingDirectory = "/run/${name}";
        ExecStart = controller;
        # Also runs on failed startup, watchdog timeout and SIGKILL.
        ExecStopPost = "${controller} restore";
        WatchdogSec = if name == "cpu-fans" then 5 else 15;
        TimeoutStartSec = 15;
        TimeoutStopSec = 5;
        Restart = "on-failure";
        RestartSec = 10;

        # PWM attributes are root-owned. Owner access needs no capabilities.
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectKernelTunables = true;
        # The hwmon index changes across boots. Both control and restore need writes.
        ReadWritePaths = [ "/sys/devices/platform/nct6775.656/hwmon" ];
        # Hide privileged host sockets while retaining watchdog notifications.
        TemporaryFileSystem = "/run:ro";
        BindPaths = [ "/run/${name}" ];
        BindReadOnlyPaths = [ "/run/systemd/notify" ];
        PrivateDevices = true;
        PrivateIPC = true;
        PrivateNetwork = true;
        PrivateTmp = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = [ "AF_UNIX" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = "@system-service";
        UMask = "0077";
      };
    }
  ) controllers;

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "fanctl";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.systemd
      ];
      text = ''
        usage() {
          echo "usage: fanctl [status] | fanctl {${targets}} [status|auto|full|firmware]"
        }

        if (( $# == 0 )) || [[ $# == 1 && $1 == status ]]; then
          exec systemctl --no-pager --lines=0 status ${
            lib.concatMapStringsSep " " (name: "${name}.service") names
          }
        fi
        if (( $# == 1 )) && [[ $1 == -h || $1 == --help ]]; then
          usage
          exit 0
        fi

        (( $# <= 2 )) || { usage >&2; exit 2; }
        case "$1" in
          ${targets}) name="$1-fans" ;;
          *) usage >&2; exit 2 ;;
        esac

        case "''${2-status}" in
          status) systemctl --no-pager --lines=0 status "$name.service" ;;
          auto|full)
            systemctl start "$name.service"
            if [[ $2 == full ]]; then
              touch "/run/$name/full"
            else
              rm -f "/run/$name/full"
            fi
            ;;
          firmware) systemctl stop "$name.service" ;;
          *) usage >&2; exit 2 ;;
        esac
      '';
    })
  ];
}
