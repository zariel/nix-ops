{ lib, pkgs, ... }:
let
  outputs = import ./outputs.nix;
  wakeDisplays = pkgs.callPackage ./wake-displays.nix { };
in
{
  # Hide the duplicate output from the boot console and every DRM session.
  boot.kernelParams = [ "video=${outputs.disabled}:d" ];

  services = {
    xserver = {
      enable = true;
      videoDrivers = [ "amdgpu" ];
      # X11 VRR fallback configuration (Wayland has native VRR support)
      deviceSection = ''
        Option "VariableRefresh" "true"
        Option "TearFree" "false"
      '';

      # Configure keymap in X11
      xkb = {
        layout = lib.mkForce "gb";
        variant = "";
        model = "pc105";
      };
    };

    displayManager = {
      # Default normal interactive logins to Niri managed by UWSM.
      defaultSession = "niri-uwsm";
      sddm = {
        enable = true;
        wayland = {
          enable = true;
          # Work around the invisible greeter cursor with Weston (SDDM #2214).
          compositor = "kwin";
        };
        settings.General.GreeterEnvironment = "QT_WAYLAND_SHELL_INTEGRATION=layer-shell,QT_SCALE_FACTOR=1.25";
      };
    };

    gnome.gnome-keyring.enable = true;

    kmscon = {
      enable = true;
      useXkbConfig = true;
      config = {
        font-name = "JetBrainsMono Nerd Font";
        font-size = 24;
        sb-size = 10000;
      };
    };

    # Enable sound with pipewire.
    pulseaudio.enable = false;

    pipewire = {
      enable = true;
      alsa = {
        enable = true;
        support32Bit = true;
      };
      pulse.enable = true;
      # If you want to use JACK applications, uncomment this
      #jack.enable = true;

      # use the example session manager (no others are packaged yet so this is enabled by default,
      # no need to redefine it in your config for now)
      #media-session.enable = true;
    };
  };

  # A greeter started without a monitor can stay grey after the KVM returns.
  # Wait in the Type=simple main process so graphical.target can still start.
  systemd.services.display-manager.script = lib.mkBefore ''
    ${wakeDisplays}/bin/wake-displays --wait-for-display
  '';

  catppuccin = {
    autoEnable = true;
    enable = true;
    flavor = "mocha";
    accent = "mauve";
    plymouth.enable = true;
    sddm = {
      enable = true;
      font = "JetBrainsMono Nerd Font";
    };
    tty.enable = true;
  };

  programs = {
    niri.enable = true;
    uwsm = {
      enable = true;
      waylandCompositors.niri = {
        prettyName = "Niri";
        comment = "Niri compositor managed by UWSM";
        binPath = "${pkgs.niri}/bin/niri-session";
      };
    };

    xwayland.enable = true;

    firefox = {
      enable = true;
      languagePacks = [ "en-GB" ];
      policies = {
        HardwareAcceleration = true;
        RequestedLocales = [ "en-GB" ];
        # Firefox checks a page marked en-US with its American dictionary whatever
        # the preferences say. This Mozilla-signed add-on replaces that dictionary
        # with en_GB-ise.
        ExtensionSettings."british-spelling-for-en-us@dictionaries" = {
          installation_mode = "force_installed";
          install_url = "file://${./british-spelling.xpi}";
        };
      };
      preferences = {
        # Restore the previous session on every start.
        "browser.startup.page" = 3;
        # Before Firefox 163, SIGTERM kills it without a clean shutdown, which it
        # counts as a crash (https://bugzilla.mozilla.org/show_bug.cgi?id=2086801).
        # Restore tabs without asking first.
        "browser.sessionstore.max_resumed_crashes" = -1;
        # The language pack doesn't include a dictionary.
        "spellchecker.dictionary_path" = "${pkgs.hunspellDicts.en_GB-ise}/share/hunspell";
        "spellchecker.dictionary" = "en-GB";
      };
    };
  };

  environment = {
    # Shells skip home-manager's session variables while this guard is set, so
    # exporting it into the session would keep login-time values in every new
    # terminal after a switch.
    sessionVariables.UWSM_NEVER_EXPORT_VARNAMES = "__HM_SESS_VARS_SOURCED";

    etc."xdg/menus/niri-session-applications.menu".source =
      "${pkgs.lxmenu-data}/etc/xdg/menus/lxde-applications.menu";
  };

  # Configure console keymap
  console.keyMap = lib.mkForce "uk";

  security = {
    pam.services.hyprlock = { };

    rtkit.enable = true;
  };

  fonts.packages = with pkgs; [
    font-awesome
    jetbrains-mono
    nerd-fonts.jetbrains-mono
  ];
}
