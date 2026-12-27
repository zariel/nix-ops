{ pkgs, ... }:
let
  lockCommand = "${pkgs.systemd}/bin/systemctl --user start niri-lock.service";
  wakeDisplays = pkgs.callPackage ./wake-displays.nix { };
in
{
  programs.hyprlock = {
    enable = true;
    settings = {
      general = {
        hide_cursor = true;
        ignore_empty_input = true;
      };

      background = [
        {
          monitor = "";
          color = "rgb(17, 17, 27)";
        }
      ];

      input-field = [
        {
          monitor = "";
          size = "320, 58";
          position = "0, -60";
          dots_center = true;
          fade_on_empty = false;
          font_color = "rgb(205, 214, 244)";
          inner_color = "rgb(30, 30, 46)";
          outer_color = "rgb(203, 166, 247)";
          check_color = "rgb(137, 180, 250)";
          fail_color = "rgb(243, 139, 168)";
          outline_thickness = 2;
          placeholder_text = ''<span foreground="##cdd6f4">$PAMPROMPT</span>'';
          fail_text = ''<span foreground="##f38ba8">Authentication failed</span>'';
        }
      ];

      label = [
        {
          monitor = "";
          text = ''cmd[update:1000] date +"%I:%M %p"'';
          color = "rgb(205, 214, 244)";
          font_size = 64;
          font_family = "JetBrainsMono Nerd Font";
          position = "0, 120";
          halign = "center";
          valign = "center";
        }
        {
          monitor = "";
          text = ''cmd[update:60000] date +"%A, %d %B"'';
          color = "rgb(166, 173, 200)";
          font_size = 18;
          font_family = "JetBrainsMono Nerd Font";
          position = "0, 65";
          halign = "center";
          valign = "center";
        }
      ];
    };
  };

  systemd.user.services = {
    niri-lock = {
      Unit = {
        Description = "Niri lock screen";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
        ConditionEnvironment = "WAYLAND_DISPLAY";
      };

      Service = {
        Type = "exec";
        ExecStart = "${pkgs.hyprlock}/bin/hyprlock --immediate-render";
        Restart = "no";
      };
    };

    gaming-display-wake = {
      Unit = {
        Description = "Wake and probe displays after KVM input reconnects";
        PartOf = [ "graphical-session.target" ];
        After = [ "graphical-session.target" ];
        ConditionEnvironment = "NIRI_SOCKET";
      };
      Service = {
        Type = "oneshot";
        ExecStart = "${wakeDisplays}/bin/wake-displays";
      };
    };
  };

  services.swayidle = {
    enable = true;
    events = {
      before-sleep = lockCommand;
      after-resume = "${wakeDisplays}/bin/wake-displays";
      lock = lockCommand;
    };
    timeouts = [
      {
        # Recheck missing displays on input, including while the session is locked.
        timeout = 5;
        command = "true";
        resumeCommand = "${wakeDisplays}/bin/wake-displays --if-disconnected";
      }
      {
        timeout = 900;
        command = lockCommand;
      }
      {
        timeout = 1200;
        command = "${pkgs.niri}/bin/niri msg action power-off-monitors";
        resumeCommand = "${wakeDisplays}/bin/wake-displays";
      }
    ];
  };
}
