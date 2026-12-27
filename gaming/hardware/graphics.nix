{ lib, pkgs, ... }:
let
  gpuProfile = pkgs.writeTextFile {
    name = "gpu-profile";
    destination = "/bin/gpu-profile";
    executable = true;
    text = "#!${pkgs.python3}/bin/python3 -I\n" + builtins.readFile ./radeon.py;
  };
in
{
  hardware = {
    graphics = {
      enable = lib.mkDefault true;
      enable32Bit = lib.mkDefault true;
      extraPackages = with pkgs; [
        intel-media-driver
        intel-compute-runtime
        vpl-gpu-rt
      ];
    };

    amdgpu = {
      initrd.enable = lib.mkDefault true;
      overdrive = {
        enable = true;
        # Add only the OverDrive bit (0x4000) for the fan curve and clock profiles.
        ppfeaturemask = "0xfff7ffff";
      };
    };
  };

  systemd.services = {
    gpu-fan-curve = {
      description = "Set the ASUS RX 9070 XT hotspot fan curve";
      wantedBy = [ "multi-user.target" ];
      serviceConfig.Type = "oneshot";
      script = ''
        # amdgpu loads in the initrd. Match the board even if DRM numbering changes.
        for gpu in /sys/bus/pci/drivers/amdgpu/*:*; do
          [[ -e "$gpu/uevent" ]] || continue
          grep -qx 'PCI_SUBSYS_ID=1043:061A' "$gpu/uevent" || continue

          # Keep the fans spinning at the curve minimum between bursts of load.
          controls="$gpu/gpu_od/fan_ctrl"
          echo 0 > "$controls/fan_zero_rpm_enable"
          echo c > "$controls/fan_zero_rpm_enable"

          # Each point requires a separate sysfs write before the firmware commit.
          curve="$controls/fan_curve"
          for point in "0 50 30" "1 65 40" "2 75 55" "3 90 76" "4 98 100"; do
            echo "$point" > "$curve"
          done
          echo c > "$curve"
        done
      '';
    };

    gpu-profile = {
      description = "Set the ASUS RX 9070 XT boot profile";
      wantedBy = [ "multi-user.target" ];
      # The fan curve and clocks share the driver's OverDrive commit operation.
      after = [ "gpu-fan-curve.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${gpuProfile}/bin/gpu-profile 1325";
      };
    };
  };

  environment.systemPackages = [ gpuProfile ];
}
