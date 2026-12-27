{ lib, pkgs, ... }:

{
  # Started on demand. The kernel returns to its default scheduler on exit.
  systemd.services.scx-lavd = {
    description = "LAVD gaming CPU scheduler";
    serviceConfig = {
      Type = "exec";
      ExecStart = "${lib.getExe' pkgs.scx.rustscheds "scx_lavd"} --performance";
      KillSignal = "SIGINT";
      TimeoutStartSec = 15;
    };
    # Only one sched_ext scheduler can attach. Without this check, postStart
    # could mistake a scheduler started elsewhere for this one.
    preStart = ''
      if [[ $(< /sys/kernel/sched_ext/state) != disabled ]]; then
        echo "another sched_ext scheduler is already running" >&2
        exit 1
      fi
    '';
    # The process starts before its scheduler attaches.
    postStart = ''
      until [[ $(< /sys/kernel/sched_ext/state) == enabled ]]; do
        sleep 0.1
      done
    '';
  };

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "lavd";
      text = ''
        case "$*" in
          start|stop) exec sudo systemctl "$1" scx-lavd.service ;;
          status) exec systemctl --no-pager status scx-lavd.service ;;
          *) echo "Usage: lavd {start|stop|status}" >&2; exit 2 ;;
        esac
      '';
    })
  ];
}
