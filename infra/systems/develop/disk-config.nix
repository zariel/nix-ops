{ ... }:
let
  mountOptions = [
    "compress=zstd:1"
    "noatime"
    "discard=async"
    # Katl creates and retires cache subvolumes as the build user.
    "user_subvol_rm_allowed"
  ];
in
{
  disko.devices.disk.develop = {
    type = "disk";
    device = "/dev/sda";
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
            mountOptions = [ "umask=0077" ];
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            subvolumes = {
              "@" = {
                mountpoint = "/";
                inherit mountOptions;
              };
              "@home" = {
                mountpoint = "/home";
                inherit mountOptions;
              };
              "@nix" = {
                mountpoint = "/nix";
                inherit mountOptions;
              };
            };
          };
        };
      };
    };
  };
}
