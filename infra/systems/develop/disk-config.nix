{ ... }:
{
  disko.devices = {
    disk.main = {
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
              type = "bcachefs";
              filesystem = "root";
              # The hypervisor's volume is thin, so space freed here returns to
              # its pool only once it is discarded.
              extraFormatArgs = [ "--discard" ];
            };
          };
        };
      };
    };

    bcachefs_filesystems.root = {
      type = "bcachefs_filesystem";
      uuid = "433b6e78-fb4f-4775-9f89-73b9c6f608f2";
      mountpoint = "/";
      extraFormatArgs = [ "--compression=lz4" ];
      # A subvolume can be snapshotted and rolled back without the system. It
      # is reached through its parent, so it needs no mount of its own.
      subvolumes."home/chris" = { };
    };
  };
}
