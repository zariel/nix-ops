{ pkgs, osConfig, ... }:
let
  outputs = import ./outputs.nix;
  fullscreen = import ./fullscreen.nix { inherit pkgs; };
  vrr = "${pkgs.niri}/bin/niri msg output ${outputs.primary} vrr";
  lockCommand = "${pkgs.systemd}/bin/systemctl --user start niri-lock.service";
  powerMenu = import ./power-menu.nix { inherit pkgs; };
  clipboardShortcut = pkgs.writeShellScript "niri-clipboard-shortcut" ''
    set -eu

    case "''${1-}" in
      copy)
        key="c"
        ;;
      cut)
        key="x"
        ;;
      paste)
        key="v"
        ;;
      *)
        echo "usage: niri-clipboard-shortcut copy|cut|paste" >&2
        exit 2
        ;;
    esac

    focused_app="$(
      ${pkgs.niri}/bin/niri msg --json focused-window 2>/dev/null |
        ${pkgs.jq}/bin/jq -r '.app_id // empty'
    )"

    case "$focused_app" in
      Alacritty|com.mitchellh.ghostty|foot|footclient|kitty|org.gnome.Console|org.kde.konsole|org.wezfurlong.wezterm)
        exec ${pkgs.wtype}/bin/wtype \
          -M ctrl -M shift -P "$key" -p "$key" -m shift -m ctrl
        ;;
      *)
        exec ${pkgs.wtype}/bin/wtype \
          -M ctrl -P "$key" -p "$key" -m ctrl
        ;;
    esac
  '';
  copyTmuxSelection = pkgs.writeShellScript "copy-tmux-selection" ''
    set -eu

    selection_file="$(${pkgs.coreutils}/bin/mktemp --tmpdir niri-tmux-copy.XXXXXX)"
    trap '${pkgs.coreutils}/bin/rm -f -- "$selection_file"' EXIT HUP INT TERM

    ${pkgs.coreutils}/bin/cat > "$selection_file"
    ${pkgs.wl-clipboard}/bin/wl-copy < "$selection_file"
    ${pkgs.wl-clipboard}/bin/wl-copy --primary < "$selection_file"
  '';
in
{
  xdg = {
    autostart = {
      enable = true;
      entries = [ "${osConfig.programs.steam.package}/share/applications/steam.desktop" ];
    };

    configFile."niri/config.kdl" = {
      force = true;
      text = ''
        input {
            keyboard {
                xkb {
                    layout "gb"
                    variant ""
                }
            }

            mouse {
                accel-profile "flat"
            }
        }

        output "${outputs.disabled}" {
            off
        }

        output "${outputs.primary}" {
            // The KVM limits DisplayPort to 4K at 60 Hz.
            mode "3840x2160@60.000"
            scale 1.5
        }

        layout {
            gaps 8
            background-color "#1e1e2e"

            focus-ring {
                width 3
                active-color "#cba6f7"
                inactive-color "#45475a"
                urgent-color "#f38ba8"
            }

            border {
                off
                width 2
                active-color "#89b4fa"
                inactive-color "#313244"
                urgent-color "#f38ba8"
            }

            shadow {
                on
                softness 24
                spread 3
                offset x=0 y=4
                color "#11111b80"
                inactive-color "#11111b50"
            }

            tab-indicator {
                active-color "#cba6f7"
                inactive-color "#45475a"
                urgent-color "#f38ba8"
            }

            insert-hint {
                color "#fab38780"
            }
        }

        prefer-no-csd

        hotkey-overlay {
            skip-at-startup
        }

        window-rule {
            match app-id=r#"firefox$"#
            exclude title="^Picture-in-Picture$"

            open-maximized true
        }

        /-window-rule {
            match app-id=r#"firefox$"# title="^Picture-in-Picture$"

            open-fullscreen false
            open-floating true
            default-column-width { fixed 480; }
            default-window-height { fixed 270; }
        }

        window-rule {
            match app-id=r#"^steam$"# title=r#"^notificationtoasts_\d+_desktop$"#

            open-focused false
            default-floating-position x=8 y=8 relative-to="bottom-right"
        }

        window-rule {
            match app-id=r#"^mpv$"#

            open-fullscreen true
        }

        window-rule {
            match app-id=r#"^org\.kde\.kalk$"#

            open-floating true
        }

        window-rule {
            match app-id=r#"^Alacritty$"#

            draw-border-with-background false
        }

        binds {
            Mod+Shift+Slash { show-hotkey-overlay; }
            Mod+T { spawn "${pkgs.ghostty}/bin/ghostty" "+new-window"; }
            Mod+Return { spawn "${pkgs.ghostty}/bin/ghostty" "+new-window"; }
            Mod+D { spawn "${pkgs.fuzzel}/bin/fuzzel"; }
            Mod+E { spawn "${pkgs.kdePackages.dolphin}/bin/dolphin"; }
            Mod+B { spawn "${pkgs.firefox}/bin/firefox"; }
            Mod+N { spawn "${pkgs.swaynotificationcenter}/bin/swaync-client" "-t" "-sw"; }
            Mod+Shift+N { spawn "${pkgs.swaynotificationcenter}/bin/swaync-client" "-d" "-sw"; }
            Mod+Ctrl+N allow-inhibiting=false repeat=false { spawn "night-light" "toggle"; }
            Mod+Alt+L { spawn-sh "${lockCommand}"; }
            Mod+Ctrl+Shift+P allow-when-locked=true allow-inhibiting=false repeat=false { spawn "wake-displays"; }
            Mod+Shift+E { spawn "${powerMenu}/bin/power-menu"; }
            Mod+Ctrl+Shift+E { quit; }

            Mod+Q { close-window; }
            Mod+F { maximize-column; }
            Mod+Shift+F { fullscreen-window; }
            Mod+V { toggle-window-floating; }
            Mod+O { toggle-overview; }

            Mod+Left  { focus-column-left; }
            Mod+Down  { focus-window-down; }
            Mod+Up    { focus-window-up; }
            Mod+Right { focus-column-right; }
            Mod+H     { focus-column-left; }
            Mod+J     { focus-window-down; }
            Mod+K     { focus-window-up; }
            Mod+L     { focus-column-right; }

            Mod+Ctrl+Left  { move-column-left; }
            Mod+Ctrl+Down  { move-window-down; }
            Mod+Ctrl+Up    { move-window-up; }
            Mod+Ctrl+Right { move-column-right; }
            Mod+Ctrl+H     { move-column-left; }
            Mod+Ctrl+J     { move-window-down; }
            Mod+Ctrl+K     { move-window-up; }
            Mod+Ctrl+L     { move-column-right; }

            Mod+R       { switch-preset-column-width; }
            Mod+Shift+R { switch-preset-column-width-back; }
            Mod+C       { center-column; }

            Mod+Page_Down { focus-workspace-down; }
            Mod+Page_Up   { focus-workspace-up; }
            Mod+U         { focus-workspace-down; }
            Mod+I         { focus-workspace-up; }

            Mod+Ctrl+Page_Down { move-column-to-workspace-down; }
            Mod+Ctrl+Page_Up   { move-column-to-workspace-up; }
            Mod+Ctrl+U         { move-column-to-workspace-down; }
            Mod+Ctrl+I         { move-column-to-workspace-up; }

            Mod+Ctrl+Shift+Page_Down repeat=false { move-window-to-new-workspace-below; }
            Mod+Ctrl+Shift+Page_Up   repeat=false { move-window-to-new-workspace-above; }

            Mod+Shift+Page_Down { move-workspace-down; }
            Mod+Shift+Page_Up   { move-workspace-up; }
            Mod+Shift+U         { move-workspace-down; }
            Mod+Shift+I         { move-workspace-up; }

            Mod+WheelScrollDown cooldown-ms=150 { focus-workspace-down; }
            Mod+WheelScrollUp cooldown-ms=150 { focus-workspace-up; }

            Print { screenshot; }
            Ctrl+Print { screenshot-screen; }
            Alt+Print { screenshot-window; }

            XF86AudioRaiseVolume allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--output-volume" "+10" "--max-volume" "100"; }
            XF86AudioLowerVolume allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--output-volume" "-10"; }
            XF86AudioMute allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--output-volume" "mute-toggle"; }
            XF86AudioMicMute allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--input-volume" "mute-toggle"; }
            XF86AudioPlay allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--playerctl" "play-pause"; }
            XF86AudioNext allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--playerctl" "next"; }
            XF86AudioPrev allow-when-locked=true { spawn "${pkgs.swayosd}/bin/swayosd-client" "--playerctl" "prev"; }

            // QMK's semantic clipboard HID keycodes arrive as these XKB keysyms.
            // Translate them to each focused application's conventional shortcut.
            XF86Copy repeat=false { spawn "${clipboardShortcut}" "copy"; }
            XF86Cut repeat=false { spawn "${clipboardShortcut}" "cut"; }
            XF86Paste repeat=false { spawn "${clipboardShortcut}" "paste"; }
        }
      '';
    };
  };

  programs.tmux.extraConfig = ''
    # Make tmux selections available to both explicit paste and middle-click paste.
    bind -T copy-mode-vi Enter send-keys -X copy-pipe-and-cancel "${copyTmuxSelection}"
    bind-key -T copy-mode-vi MouseDragEnd1Pane send -X copy-pipe-and-cancel "${copyTmuxSelection}"
  '';

  systemd.user.services = {
    niri-vrr = {
      Unit = {
        Description = "Enable VRR while a fullscreen window has focus";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
        ConditionEnvironment = [
          "WAYLAND_DISPLAY"
          "XDG_CURRENT_DESKTOP=niri"
        ];
      };
      Service = {
        ExecStart = fullscreen.watch {
          name = "niri-watch-vrr";
          enter = "${vrr} on";
          leave = "${vrr} off";
        };
        ExecStopPost = "-${vrr} off";
        Restart = "on-failure";
        RestartSec = "2s";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    onepassword = {
      Unit = {
        Description = "1Password";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
      };
      Service = {
        ExecStart = "${osConfig.programs._1password-gui.package}/bin/1password --silent";
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    niri-firefox = {
      Unit = {
        Description = "Firefox autostart for Niri";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
        ConditionEnvironment = "XDG_CURRENT_DESKTOP=niri";
      };
      Service = {
        ExecStart = "${pkgs.firefox}/bin/firefox";
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };
  };
}
