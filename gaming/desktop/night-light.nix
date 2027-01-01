{ pkgs, ... }:
let
  toml = pkgs.formats.toml { };
  solar = {
    transition_mode = "geo";
    latitude = 51.5;
    longitude = -0.1;
    day_temp = 6500;
    day_gamma = 100;
  };

  evening = "21:30";
  night = "23:00";
  # Both solar profiles are at full daylight at noon, so switching back then
  # preserves the night profile through sunrise without a visible change.
  reset = "12:00";
  fullscreenPreset = "fullscreen";
  # Remove this patch and switch to Niri IPC when fullscreen events are available.
  # https://github.com/niri-wm/niri/discussions/1843
  wlrctl = pkgs.wlrctl.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./wlrctl-waituntilgone.patch ];
  });
  fullscreenWindow = pkgs.writeShellScript "sunsetr-fullscreen-window" ''
    exec ${wlrctl}/bin/wlrctl toplevel "$1" state:active state:fullscreen
  '';
  reload = "${pkgs.systemd}/bin/systemctl --user try-reload-or-restart sunsetr.service";
  schedule = pkgs.writeShellScript "sunsetr-schedule" ''
    now=$(${pkgs.coreutils}/bin/date +%H:%M)
    if ${fullscreenWindow} find; then
      preset=${fullscreenPreset}
    elif [[ $now < ${reset} || $now > ${night} || $now == ${night} ]]; then
      preset=night
    elif [[ $now < ${evening} ]]; then
      preset=default
    else
      preset=evening
    fi

    # Reapplying the active preset toggles it off in a running Sunsetr.
    if [[ $1 == reload && $(${pkgs.sunsetr}/bin/sunsetr preset active) == "$preset" ]]; then
      exit 0
    fi
    exec ${pkgs.sunsetr}/bin/sunsetr preset "$preset"
  '';

  watchFullscreen = pkgs.writeShellScript "sunsetr-watch-fullscreen" ''
    set -e
    while true; do
      ${reload}
      ${fullscreenWindow} waitfor
      ${reload}
      ${fullscreenWindow} waituntilgone
    done
  '';

  nightLight = pkgs.writeShellApplication {
    name = "night-light";
    runtimeInputs = [
      pkgs.jq
      pkgs.sunsetr
      pkgs.systemd
    ];
    text = ''
      case "''${1:-status}" in
        toggle)
          if systemctl --user is-active --quiet sunsetr.service; then
            systemctl --user stop sunsetr.service
          else
            systemctl --user start sunsetr.service
          fi
          ;;
        status)
          state="$(systemctl --user is-active sunsetr.service || true)"
          case "$state" in
            active)
              icon=""
              class="enabled"
              tooltip="Night light: London sunrise/sunset, evening at ${evening}, night at ${night}"
              if [[ $(sunsetr preset active) == ${fullscreenPreset} ]]; then
                icon=""
                class="disabled"
                tooltip="Night light: paused for fullscreen"
              fi
              ;;
            failed)
              icon=""
              class="failed"
              tooltip="Night light: service failed"
              ;;
            *)
              icon=""
              class="disabled"
              tooltip="Night light: off"
              ;;
          esac

          jq -cn --arg text "$icon" --arg class "$class" \
            --arg tooltip "$tooltip" \
            '{text: $text, class: $class, tooltip: ($tooltip + "\nClick or Super+Ctrl+N to toggle")}'
          ;;
        *)
          echo "usage: night-light [status|toggle]" >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  home.packages = [
    nightLight
    pkgs.sunsetr
  ];

  xdg.configFile = {
    "sunsetr/sunsetr.toml".source = toml.generate "sunsetr.toml" (
      solar
      // {
        night_temp = 3800;
        night_gamma = 95;
      }
    );
    "sunsetr/presets/evening/sunsetr.toml".source = toml.generate "evening.toml" {
      transition_mode = "finish_by";

      day_temp = 3800;
      day_gamma = 95;

      night_temp = 1900;
      night_gamma = 70;

      sunset = "${night}:00";
      sunrise = "07:00:00";
      transition_duration = 90;

      smoothing = true;
    };
    "sunsetr/presets/night/sunsetr.toml".source = toml.generate "night.toml" (
      solar
      // {
        night_temp = 1900;
        night_gamma = 70;
      }
    );
    "sunsetr/presets/${fullscreenPreset}/sunsetr.toml".source = toml.generate "fullscreen.toml" {
      transition_mode = "static";
      static_temp = 6500;
      static_gamma = 100;
    };
  };

  systemd.user = {
    services = {
      sunsetr = {
        Unit = {
          Description = "Night light";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
          ConditionEnvironment = [
            "WAYLAND_DISPLAY"
            "XDG_CURRENT_DESKTOP=niri"
          ];
        };
        Service = {
          ExecStart = "${schedule} start";
          ExecReload = "${schedule} reload";
          Restart = "on-failure";
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };

      sunsetr-schedule.Service = {
        Type = "oneshot";
        # Respect the manual toggle when a scheduled transition fires.
        ExecStart = reload;
      };

      sunsetr-fullscreen = {
        Unit = {
          Description = "Pause night light for fullscreen windows";
          PartOf = [ "graphical-session.target" ];
          After = [ "sunsetr.service" ];
          ConditionEnvironment = [
            "WAYLAND_DISPLAY"
            "XDG_CURRENT_DESKTOP=niri"
          ];
        };
        Service = {
          ExecStart = watchFullscreen;
          Restart = "on-failure";
          RestartSec = "2s";
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };
    };

    timers.sunsetr-schedule = {
      Unit.PartOf = [ "graphical-session.target" ];
      Timer = {
        OnCalendar = [
          reset
          evening
          night
        ];
        AccuracySec = "1s";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };

  programs.waybar.settings.mainBar."custom/night-light" = {
    exec = "${nightLight}/bin/night-light status";
    return-type = "json";
    interval = 2;
    on-click = "${nightLight}/bin/night-light toggle";
    tooltip = true;
  };
}
