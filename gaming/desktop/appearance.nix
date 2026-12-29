{ pkgs, lib, ... }:
{
  catppuccin = {
    autoEnable = true;
    enable = true;
    flavor = "mocha";
    accent = "mauve";

    fuzzel.enable = true;
    gtk.icon.enable = true;
    mangohud.enable = false;
    mpv.enable = true;
    yazi.enable = true;
    zathura.enable = true;

    kvantum = {
      enable = true;
      flavor = "mocha";
      accent = "mauve";
    };
  };

  qt = {
    enable = true;
    platformTheme = {
      name = "kde";
      package = pkgs.kdePackages.plasma-integration;
    };
    style.name = "kvantum";
  };

  gtk.enable = true;
  home = {
    file."/home/chris/.gtkrc-2.0".force = lib.mkForce true;

    pointerCursor = {
      enable = true;
      name = "catppuccin-mocha-mauve-cursors";
      package = pkgs.catppuccin-cursors.mochaMauve;
    };
  };

  programs = {
    alacritty = {
      enable = true;
      theme = "catppuccin_mocha";
      settings.window.decorations = "None";
    };

    fuzzel.enable = true;

    ghostty = {
      enable = true;
      systemd.enable = true;
      settings = {
        theme = "Catppuccin Mocha";
        copy-on-select = "both";
        shell-integration-features = [
          "ssh-env"
        ];
      };
    };
  };

  # Rune’s built-in Mocha uses lavender for the interface accent.
  xdg.configFile."rex-rune/themes/mocha-mauve.toml".text = ''
    name = "Catppuccin Mocha (Mauve)"
    appearance = "dark"
    ground = "#1e1e2e"
    sidebar = "#181825"
    card = "#313244"
    popover = "#313244"
    ink = "#cdd6f4"
    muted = "#a6adc8"
    accent = "#cba6f7"
    accent2 = "#89b4fa"
    on_accent = "#1e1e2e"
    live = "#a6e3a1"
    warning = "#f9e2af"
    danger = "#f38ba8"
    terminal_selection = "#45475a"
  '';

  xdg.configFile."systemd/user/app-com.mitchellh.ghostty.service.d/session.conf".text = ''
    [Unit]
    PartOf=graphical-session.target
  '';
}
