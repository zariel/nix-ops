{
  config,
  pkgs,
  osConfig,
  ...
}:
let
  protonGeBin10 = pkgs.callPackage ./proton-ge-bin-10.nix { };
  goverlay = pkgs.goverlay.override {
    lazarus-qt6 = pkgs.lazarus-qt6.overrideAttrs (oldAttrs: {
      postInstall =
        builtins.replaceStrings
          [ "sed -re 's/-rpath [^ ]+//g'" ]
          [ "sed -re 's/-rpath [^ ]+//g; s/ +/ /g; s/^ //; s/ $//'" ]
          oldAttrs.postInstall;
    });
  };
in
{
  imports = [ ./mangohud.nix ];

  home.packages = with pkgs; [
    wineWow64Packages.full
    winetricks
    vulkan-tools
    discord

    gamescope
    goverlay
    umu-launcher

    (nvtop.override { amd = true; })
    corectrl

    mediainfo
    zmk-studio
    go
    gopls
  ];

  programs = {
    anomalyMods = {
      enable = false;
      baseDir = "${config.home.homeDirectory}/games/anomaly";
      versions."v1.5.3" = [
        { name = "gamma"; }
      ];
    };

    lutris = {
      enable = true;
      steamPackage = osConfig.programs.steam.package;
      winePackages = with pkgs; [
        wineWow64Packages.full
      ];
      protonPackages = with pkgs; [
        proton-ge-bin
        protonGeBin10
      ];
      extraPackages = with pkgs; [
        mangohud
        winetricks
        gamescope
        osConfig.programs.gamemode.package
        umu-launcher
        vulkan-tools
      ];
    };
  };
}
