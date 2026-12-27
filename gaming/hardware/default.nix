{ pkgs, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./devices.nix
    ./graphics.nix
    ./fans.nix
    ./lavd.nix
  ];

  boot = {
    tmp.cleanOnBoot = true;

    loader = {
      systemd-boot = {
        enable = true;
        memtest86.enable = true;
      };
      efi.canTouchEfiVariables = true;
      timeout = 5;
    };

    plymouth = {
      enable = true;
    };

    consoleLogLevel = 3;
    kernelPackages = pkgs.linuxPackages_latest;
    kernelModules = [
      "nct6775"
      "vhost_vsock"
    ];
    kernelParams = [
      "split_lock_detect=off"
      # "amdgpu.freesync_video=1" # Enable FreeSync for video playback
      # "amdgpu.dc=1" # Explicitly enable Display Core (required for DSC)
      # "amdgpu.dc_log=1"  # Uncomment to enable verbose DC debug logging

      "quiet"
      "splash"
      "boot.shell_on_fail"
      "udev.log_priority=3"
      "rd.systemd.show_status=auto"
      # Keep the firmware/Plymouth framebuffer alive through the handoff to the
      # display manager where the AMD driver supports it.
      "amdgpu.seamless=1"
      "intel_iommu=on"
      "pcie_aspm.policy=powersupersave"

      # disable NVME power saving
      # "nvme_core.default_ps_max_latency_us=0"
    ];

    kernel = {
      sysctl = {
        "vm.max_map_count" = 2147483642; # Required for many modern games
        "vm.swappiness" = 20; # Prefer RAM/file cache for gaming; still use zram under pressure
        "fs.file-max" = 524288; # Increase file descriptor limit
      };
      sysfs = {
        devices.system.cpu.intel_pstate.hwp_dynamic_boost = 1;
      };
    };
  };

  hardware.cpu.intel.updateMicrocode = true;

  services = {
    # Keep CPU governor/EPP management independent of the desktop session.
    power-profiles-daemon.enable = true;
    fwupd.enable = true;
  };

  # Use latest kernel via the top-level package so programs.ccache can wrap it.
  # boot.kernelPackages = pkgs.linuxPackagesFor pkgs.linux_latest;

  # TP-Link UB600 / Realtek 8761BUV advertises as 37ad:0600, but kernels before
  # the upstream quirk bind it as generic btusb and skip Realtek firmware setup.
  # Upstream patch: https://www.spinics.net/lists/linux-bluetooth/msg129364.html
  # boot.kernelPatches = [
  #   {
  #     name = "tp-link-ub600-realtek-8761buv";
  #     patch = ./patches/tp-link-ub600-realtek-8761buv.patch;
  #   }
  # ];
}
