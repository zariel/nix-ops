{ ... }:
{
  disko.devices.disk.main = {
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
            type = "filesystem";
            format = "bcachefs";
            # The hypervisor's volume is thin, so space freed here returns to
            # its pool only once it is discarded.
            extraArgs = [ "--discard" ];
            mountpoint = "/";
          };
        };
      };
    };
  };
}
