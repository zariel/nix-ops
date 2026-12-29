{ lib, ... }:
let
  nfsOptions = "noatime,vers=4.2,nconnect=8,rsize=1048576,wsize=1048576";
  shares = [
    {
      what = "nas.cbannister.casa:/mnt/bighorse/arr";
      where = "/mnt/bighorse/arr";
      mountConfig.Options = nfsOptions;
    }
    {
      what = "nas.cbannister.casa:/mnt/bighorse/music";
      where = "/mnt/music";
      mountConfig.Options = "ro,${nfsOptions}";
    }
  ];
in
{
  imports = [ ../disk-config.nix ];

  systemd = {
    tmpfiles.rules = lib.mkAfter [
      "q /tmp 1777 root root 2d"
      "d /var/cache/ccache 0770 root nixbld -"
      "d /var/lib/nix-remote-builder 0700 root root -"
      "d /srv/steam-library 2775 root steam -"
      "d /srv/steam-library/steamapps 2775 root steam -"
      "a+ /srv/steam-library - - - - group:steam:rwx,default:group:steam:rwx,mask::rwx,default:mask::rwx"
      "a+ /srv/steam-library/steamapps - - - - group:steam:rwx,default:group:steam:rwx,mask::rwx,default:mask::rwx"
    ];

    mounts = map (share: share // { type = "nfs"; }) shares;

    automounts = map (share: {
      inherit (share) where;
      wantedBy = [ "multi-user.target" ];
      automountConfig.TimeoutIdleSec = "600";
    }) shares;
  };

  services = {
    fstrim.enable = true;
    rpcbind.enable = true; # needed for NFS
  };

  # disk-config.nix provides the disk-backed swapfile that hibernation needs.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 60;
    priority = 100;
  };

  boot.supportedFilesystems = [ "nfs" ];
}
