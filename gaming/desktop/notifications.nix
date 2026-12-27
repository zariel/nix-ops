{ lib, pkgs, ... }:
let
  swayosd = pkgs.swayosd.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./swayosd-top-right.patch ];
  });
  swayosdStyle = pkgs.writeText "swayosd-style.css" ''
    window#osd {
      border: 1px solid rgba(108, 112, 134, 0.65);
      border-radius: 14px;
      background: rgba(30, 30, 46, 0.9);
      box-shadow: 0 8px 24px rgba(17, 17, 27, 0.45);
      font-family: "Noto Sans", sans-serif;
      font-size: 12px;
    }

    window#osd #container {
      margin: 10px 12px;
    }

    window#osd image,
    window#osd label {
      color: #cdd6f4;
    }

    window#osd label {
      font-weight: 600;
    }

    window#osd progressbar,
    window#osd segmentedprogress {
      min-height: 4px;
      border: none;
      border-radius: 999px;
      background: transparent;
    }

    window#osd trough,
    window#osd segment {
      min-height: inherit;
      border: none;
      border-radius: inherit;
      background: #45475a;
    }

    window#osd progress,
    window#osd segment.active {
      min-height: inherit;
      border: none;
      border-radius: inherit;
      background: #cba6f7;
    }
  '';
  keyboardBluetoothNotifications = pkgs.writeShellScript "keyboard-bluetooth-notifications" ''
    set -eu

    device_name="TOTEM"
    device_path="/org/bluez/hci0/dev_ED_29_B4_2A_68_9C"
    pending_property=""

    notify() {
      ${pkgs.libnotify}/bin/notify-send \
        --app-name="Bluetooth" \
        --icon="$1" \
        "$2" \
        "$3"
    }

    ${pkgs.coreutils}/bin/stdbuf -oL ${pkgs.dbus}/bin/dbus-monitor --system \
      "type='signal',sender='org.bluez',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged',path='$device_path'" |
      while IFS= read -r line; do
        case "$line" in
          *'string "Connected"'*)
            pending_property="connected"
            ;;
          *'string "Paired"'*)
            pending_property="paired"
            ;;
          *'boolean true'*)
            case "$pending_property" in
              connected)
                notify bluetooth-active "$device_name connected" "Keyboard is ready"
                ;;
              paired)
                notify bluetooth-active "$device_name paired" "Keyboard pairing saved"
                ;;
            esac
            pending_property=""
            ;;
          *'boolean false'*)
            case "$pending_property" in
              connected)
                notify bluetooth-disabled "$device_name disconnected" "Keyboard connection lost"
                ;;
              paired)
                notify bluetooth-disabled "$device_name unpaired" "Keyboard pairing removed"
                ;;
            esac
            pending_property=""
            ;;
        esac
      done
  '';
in
{
  services = {
    swaync = {
      enable = true;
      settings = {
        positionX = "right";
        positionY = "top";
        layer = "overlay";
        control-center-layer = "overlay";
        layer-shell = true;
        cssPriority = "user";
        control-center-margin-top = 8;
        control-center-margin-bottom = 8;
        control-center-margin-right = 8;
        control-center-margin-left = 8;
        control-center-width = 420;
        control-center-height = 640;
        notification-window-width = 360;
        notification-icon-size = 40;
        notification-body-image-height = 120;
        notification-body-image-width = 200;
        notification-grouping = true;
        relative-timestamps = true;
        fit-to-screen = true;
        keyboard-shortcuts = true;
        transition-time = 150;
        timeout = 5;
        timeout-low = 3;
        timeout-critical = 0;
        hide-on-action = true;
        hide-on-clear = true;
        widgets = [
          "title"
          "dnd"
          "notifications"
        ];
        widget-config = {
          title = {
            text = "Notifications";
            clear-all-button = true;
            button-text = "Clear all";
          };
          dnd.text = "Do Not Disturb";
          notifications.vexpand = true;
        };
      };
      style = lib.mkForce ''
        :root {
          --cc-bg: rgba(30, 30, 46, 0.96);
          --noti-border-color: rgba(108, 112, 134, 0.55);
          --noti-bg: 30, 30, 46;
          --noti-bg-alpha: 0.9;
          --noti-bg-darker: rgb(17, 17, 27);
          --noti-bg-hover: rgb(49, 50, 68);
          --noti-bg-focus: rgba(203, 166, 247, 0.18);
          --noti-close-bg: rgb(69, 71, 90);
          --noti-close-bg-hover: rgb(243, 139, 168);
          --text-color: rgb(205, 214, 244);
          --text-color-disabled: rgb(108, 112, 134);
          --bg-selected: rgb(203, 166, 247);
          --border-radius: 14px;
          --notification-icon-size: 40px;
          --notification-shadow: 0 8px 24px rgba(17, 17, 27, 0.45);
          --font-size-body: 12px;
          --font-size-summary: 13px;
        }

        * {
          font-family: "Noto Sans", sans-serif;
        }

        .control-center {
          border: 1px solid rgba(108, 112, 134, 0.65);
          box-shadow: 0 12px 36px rgba(17, 17, 27, 0.5);
        }

        .notification-row .notification-background {
          padding: 5px 8px;
        }

        .notification-row .notification-background .notification .notification-default-action {
          padding: 6px;
        }

        .notification.critical {
          border-color: #f38ba8;
        }

        .widget-title > button,
        .widget-dnd > switch {
          color: #cdd6f4;
          background: #45475a;
        }

        .widget-title > button:hover {
          background: #585b70;
        }

        .widget-dnd > switch:checked {
          background: #cba6f7;
        }
      '';
    };

    swayosd = {
      enable = true;
      package = swayosd;
      stylePath = swayosdStyle;
      topMargin = 0.08;
    };
  };

  xdg.configFile."swayosd/config.toml".text = ''
    [server]
    duration = 3000
  '';

  systemd.user.services.keyboard-bluetooth-notifications = {
    Unit = {
      Description = "Notify when the TOTEM keyboard Bluetooth state changes";
      PartOf = [ "graphical-session.target" ];
      After = [
        "graphical-session.target"
        "swaync.service"
      ];
    };

    Install.WantedBy = [ "graphical-session.target" ];

    Service = {
      Type = "exec";
      ExecStart = "${keyboardBluetoothNotifications}";
      Restart = "always";
      RestartSec = 2;
    };
  };
}
