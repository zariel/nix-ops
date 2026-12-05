{ pkgs, ... }:

let
  btrfsMountOptions = [
    "compress=zstd:1"
    "noatime"
  ];
in
{
  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/disk/by-id/nvme-SAMSUNG_MZ1LB3T8HMLA-00007_S46FNA0N900402";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          type = "EF00";
          size = "1G";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [
              "fmask=0077"
              "dmask=0077"
            ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            extraArgs = [
              "-f"
              "-L"
              "gaming"
            ];
            subvolumes = {
              "@" = {
                mountpoint = "/";
                mountOptions = btrfsMountOptions;
              };
              "@home" = {
                mountpoint = "/home";
                mountOptions = btrfsMountOptions;
              };
              "@nix" = {
                mountpoint = "/nix";
                mountOptions = btrfsMountOptions;
              };
              "@log" = {
                mountpoint = "/var/log";
                mountOptions = btrfsMountOptions;
              };
              "@steam-library" = {
                mountpoint = "/srv/steam-library";
                mountOptions = btrfsMountOptions;
              };
              # Hibernation needs disk-backed swap. A Btrfs swapfile must be
              # NOCOW and outside any snapshotted subvolume, so it has its own.
              "@swap" = {
                mountpoint = "/swap";
                mountOptions = [ "noatime" ];
                swap.swapfile = {
                  size = "64G";
                  priority = 10;
                };
              };
            };
          };
        };
      };
    };
  };

  # This configuration mounts the Btrfs layout above. Activating it while the
  # old ext4 root is still in place would leave the next boot without a root
  # filesystem, so refuse until REINSTALL.md has moved the system onto Btrfs.
  system.preSwitchChecks.btrfsRoot = ''
    fstype=$(${pkgs.coreutils}/bin/stat -f -c %T /)
    if [ "$fstype" != btrfs ]; then
      echo "Refusing to activate: / is $fstype, not the Btrfs layout in disk-config.nix. Reinstall with systems/gaming/REINSTALL.md." >&2
      exit 1
    fi
  '';
}
