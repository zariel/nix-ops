{ pkgs, ... }:
let
  wakeDisplays = pkgs.callPackage ./wake-displays.nix { };
  powerMenu = import ./power-menu.nix { inherit pkgs; };
in
{
  imports = [
    ./appearance.nix
    ./default-apps.nix
    ./idle.nix
    ./notifications.nix
    ./waybar.nix
    ./night-light.nix
    ./niri-session.nix
  ];

  # Home Manager's default sd-switch restarts changed user units during
  # activation. In a UWSM session, those units are tied to graphical-session.target,
  # so restarting them can complete UWSM's bind-PID unit and end the compositor.
  systemd.user.startServices = "suggest";

  home.packages = with pkgs; [
    wakeDisplays
    powerMenu
    (callPackage ./rex-rune.nix { })
    xwayland-satellite
    pavucontrol
    playerctl
    wl-clipboard
    grim
    slurp
  ];

  programs.mpv = {
    enable = true;
    config = {
      hwdec = "vulkan";
      vo = "gpu-next";
      gpu-api = "vulkan";
    };
  };
}
