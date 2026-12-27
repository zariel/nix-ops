{ network, podman }:
{ lib, pkgs, ... }:
let
  containerUnits = [
    "kokoro.service"
    "radiance.service"
    "open-webui.service"
    "searxng.service"
  ];
  # Name every unit explicitly so systemctl waits for the entire stack to stop.
  stackUnits = containerUnits ++ [
    "local-ai-network.service"
    "uwsgi.service"
    "searx-init.service"
  ];
in
{
  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "localai";
      text = ''
        case "$*" in
          start|stop) exec sudo systemctl "$1" ${lib.escapeShellArgs stackUnits} ;;
          *) echo "Usage: localai {start|stop}" >&2; exit 2 ;;
        esac
      '';
    })
  ];

  systemd.services.local-ai-network = {
    description = "Podman network for local AI services";
    requiredBy = containerUnits;
    before = containerUnits;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${podman} network create --ignore ${network}";
    };
  };
}
