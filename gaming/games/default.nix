{
  pkgs,
  proton-cachy,
  ...
}:
let
  gamemodeSteamCompat = import ./gamemode-steam-compat.nix { inherit pkgs; };
  protonGeBin10 = pkgs.callPackage ./proton-ge-bin-10.nix { };
in
{
  programs = {
    steam = {
      enable = true;
      remotePlay.openFirewall = true;
      dedicatedServer.openFirewall = true;
      gamescopeSession.enable = true;
      package = pkgs.steam.override {
        # extraArgs = "-silent -pipewire";
        extraArgs = "-silent";
        extraEnv = {
          DRI_PRIME = "pci-0000_03_00_0";
          # LIBVA_DRIVER_NAME = "radeonsi";
          VKD3D_CONFIG = "descriptor_heap";
          PROTON_ENABLE_WAYLAND = 1;
          FOSSILIZE_DISABLE_RATE_LIMITER = 1;
        };
      };
      protontricks.enable = true;
      extraPackages = [ gamemodeSteamCompat ];
      extraCompatPackages = with pkgs; [
        proton-ge-bin
        protonGeBin10
        proton-cachy.packages.${pkgs.stdenv.hostPlatform.system}.proton-cachyos-x86_64-v3
      ];
    };

    gamemode = {
      enable = true;
      package = gamemodeSteamCompat;
      settings = {
        general = {
          renice = 10;
          # Skip the Intel iGPU power heuristic on this discrete GPU system.
          igpu_power_threshold = 10000;
          ioprio = "off";
        };
        custom = {
          start = "${pkgs.libnotify}/bin/notify-send 'GameMode started'";
          end = "${pkgs.libnotify}/bin/notify-send 'GameMode ended'";
        };
      };
    };
  };

  # Make Intel RAPL power usage readable for mangohud
  systemd.services.make-rapl-readable = {
    description = "Make Intel RAPL energy counter readable";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udev-settle.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.coreutils}/bin/chmod 444 /sys/class/powercap/intel-rapl:0/energy_uj";
      RemainAfterExit = true;
    };
  };

  # Keep broadly safe Vulkan defaults global. Proton renderer and upscaler
  # experiments are safer as per-title Steam launch options.
  environment.sessionVariables = {
    RADV_PERFTEST = "gpl,nggc"; # Enable GPL shader compilation and NGG culling
    AMD_VULKAN_ICD = "RADV"; # Use RADV driver
    PROTON_USE_NTSYNC = "1";
  };
}
