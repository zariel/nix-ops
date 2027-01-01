{ lib, pkgs, ... }:
let
  vpn = import ./waybar-vpn.nix { inherit pkgs; };
  powerMenu = import ./power-menu.nix { inherit pkgs; };
  gamemodeWaybar = pkgs.callPackage ../../packages/gamemode-waybar/package.nix { };
  keyboardBluetoothStatus = pkgs.writeShellScript "keyboard-bluetooth-status" ''
    set -eu

    device_name="TOTEM"
    device_path="/org/bluez/hci0/dev_ED_29_B4_2A_68_9C"
    connected="$(${pkgs.systemd}/bin/busctl get-property org.bluez "$device_path" org.bluez.Device1 Connected 2>/dev/null | ${pkgs.gawk}/bin/awk '{ print $2 }' || true)"

    if [ "$connected" != "true" ]; then
      ${pkgs.jq}/bin/jq -cn '{ text: "" }'
      exit 0
    fi

    percentage="$(${pkgs.systemd}/bin/busctl get-property org.bluez "$device_path" org.bluez.Battery1 Percentage 2>/dev/null | ${pkgs.gawk}/bin/awk '{ print $2 }' || true)"
    if [ -n "$percentage" ]; then
      text=" $percentage%"
      tooltip="$device_name connected • Battery $percentage%"
      pct="$percentage"
    else
      text=" on"
      tooltip="$device_name connected"
      pct="0"
    fi

    ${pkgs.jq}/bin/jq -cn \
      --arg text "$text" \
      --arg tooltip "$tooltip" \
      --argjson percentage "$pct" \
      '{ text: $text, tooltip: $tooltip, class: "connected", percentage: $percentage }'
  '';
  niriStackStatus = pkgs.callPackage ./niri-stack-status.nix { };
in
{
  programs.waybar = {
    enable = true;
    systemd.enable = true;
    settings.mainBar = {
      layer = "top";
      position = "top";
      height = 32;
      spacing = 8;
      margin = "6 8 0";

      modules-left = [
        "niri/workspaces"
        "custom/niri-stack"
      ];
      modules-right = [
        "privacy"
        "custom/gamemode"
        "custom/vpn"
        "custom/night-light"
        "systemd-failed-units"
        "idle_inhibitor"
        "custom/notifications"
        "tray"
        "custom/keyboard"
        "pulseaudio"
        "clock"
        "custom/power"
      ];

      "niri/workspaces" = {
        format = "{icon}";
        format-icons = {
          active = "●";
          default = "○";
        };
      };

      "custom/niri-stack" = {
        exec = "${niriStackStatus}";
        return-type = "json";
        restart-interval = 5;
        max-length = 120;
        escape = false;
        tooltip = true;
      };

      tray.spacing = 8;

      privacy = {
        icon-size = 16;
        transition-duration = 150;
        modules = [
          {
            type = "screenshare";
            tooltip = true;
          }
          {
            type = "audio-in";
            tooltip = true;
          }
          {
            type = "location";
            tooltip = true;
          }
        ];
      };

      "custom/gamemode" = {
        exec = "${gamemodeWaybar}/bin/gamemode-waybar";
        return-type = "json";
        restart-interval = 5;
        hide-empty-text = true;
        tooltip = true;
      };

      "custom/vpn" = {
        exec = "${vpn}/bin/waybar-vpn status";
        return-type = "json";
        interval = 2;
        on-click = "${vpn}/bin/waybar-vpn menu";
      };

      systemd-failed-units = {
        format = " {nr_failed}";
        hide-on-ok = true;
        system = true;
        user = true;
      };

      idle_inhibitor = {
        format = "{icon}";
        format-icons = {
          activated = "";
          deactivated = "";
        };
        timeout = 60;
        tooltip-format-activated = "Idle lock inhibited for up to 60 minutes";
        tooltip-format-deactivated = "Allow idle lock\nClick to inhibit for 60 minutes";
      };

      "custom/notifications" = {
        exec = "${pkgs.swaynotificationcenter}/bin/swaync-client -swb";
        return-type = "json";
        escape = true;
        format = "{icon} {0}";
        format-icons = {
          notification = "";
          none = "";
          dnd-notification = "";
          dnd-none = "";
          inhibited-notification = "";
          inhibited-none = "";
          dnd-inhibited-notification = "";
          dnd-inhibited-none = "";
        };
        on-click = "${pkgs.swaynotificationcenter}/bin/swaync-client -t -sw";
        on-click-right = "${pkgs.swaynotificationcenter}/bin/swaync-client -d -sw";
        tooltip = false;
      };

      "custom/keyboard" = {
        exec = "${keyboardBluetoothStatus}";
        return-type = "json";
        interval = 30;
        hide-empty-text = true;
        tooltip = true;
      };

      pulseaudio = {
        format = "{icon} {volume}%";
        format-muted = "muted";
        format-icons.default = [
          ""
          ""
        ];
        scroll-step = 5;
        on-click = "${pkgs.pavucontrol}/bin/pavucontrol";
      };

      clock = {
        format = "{:%a %d %b  %I:%M %p}";
        tooltip-format = "{:%A, %d %B %Y  %I:%M %p}";
      };

      "custom/power" = {
        format = "";
        tooltip = true;
        tooltip-format = "Power menu";
        on-click = "${powerMenu}/bin/power-menu";
      };
    };
    style = ''
      * {
        border: none;
        border-radius: 0;
        font-family: "JetBrainsMono Nerd Font", "Font Awesome 6 Free", sans-serif;
        font-size: 13px;
        min-height: 0;
      }

      window#waybar {
        background: rgba(17, 17, 27, 0.92);
        color: #cdd6f4;
      }

      #workspaces,
      #custom-niri-stack,
      #privacy,
      #custom-gamemode,
      #custom-vpn,
      #custom-night-light,
      #systemd-failed-units,
      #idle_inhibitor,
      #custom-notifications,
      #tray,
      #custom-keyboard,
      #pulseaudio,
      #clock,
      #custom-power {
        margin: 5px 4px;
        padding: 0 10px;
        background: #1e1e2e;
        border: 1px solid #313244;
        border-radius: 6px;
      }

      #workspaces button {
        padding: 0 5px;
        color: #6c7086;
      }

      #workspaces button.active {
        color: #cba6f7;
      }

      #custom-niri-stack {
        color: #bac2de;
      }

      #custom-niri-stack.stack {
        color: #cdd6f4;
      }

      #pulseaudio.muted {
        color: #f38ba8;
      }

      #custom-vpn.enabled,
      #custom-keyboard.connected {
        color: #a6e3a1;
      }

      #privacy-item.screenshare,
      #custom-vpn.pending,
      #custom-night-light.enabled,
      #idle_inhibitor.activated {
        color: #f9e2af;
      }

      #privacy-item.audio-in,
      #custom-vpn.failed,
      #custom-night-light.failed,
      #systemd-failed-units.degraded {
        color: #f38ba8;
      }

      #privacy-item.location,
      #custom-notifications,
      #custom-gamemode.running {
        color: #cba6f7;
      }

      #idle_inhibitor.deactivated,
      #custom-vpn.disabled,
      #custom-night-light.disabled {
        color: #6c7086;
      }

      #custom-power {
        color: #f38ba8;
      }
    '';
  };

  systemd.user.services.waybar.Unit.ConditionEnvironment = lib.mkForce "XDG_CURRENT_DESKTOP=niri";

  home.activation.restartWaybar = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    waybarChanged=
    if [[ ! -v oldGenPath ]]; then
      waybarChanged=1
    else
      for file in \
        .config/waybar/config \
        .config/waybar/style.css \
        .config/systemd/user/waybar.service
      do
        if ! ${pkgs.diffutils}/bin/cmp --quiet \
          "$oldGenPath/home-files/$file" \
          "$newGenPath/home-files/$file" 2>/dev/null
        then
          waybarChanged=1
          break
        fi
      done
    fi

    if [[ -n $waybarChanged ]] \
      && ${pkgs.systemd}/bin/systemctl --user is-active --quiet waybar.service
    then
      run ${pkgs.systemd}/bin/systemctl --user restart waybar.service
    fi
    unset waybarChanged
  '';
}
