{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Keep the unused tail available for growth or a slightly smaller replacement.
  volumes = {
    root = {
      size = "16G";
      mounts.root = "/";
    };
    state = {
      size = "16G";
      mounts.state = "/var/lib";
    };
    logs = {
      size = "8G";
      mounts.logs = "/var/log";
    };
    assets = {
      size = "32G";
      mounts = {
        matchbox = "/var/lib/gateway";
        tftp = "/var/lib/tftpboot";
      };
    };
    nix = {
      size = "64G";
      mounts.nix = "/nix";
    };
  };

  # Disko creates disks alphabetically. Format each pair once, when both
  # partitions exist. Keep the installation paths independent of SATA order.
  disk = side: serial: {
    type = "disk";
    device = "/dev/disk/by-id/ata-INTEL_SSDSC2BB240G6_${serial}";
    content = {
      type = "gpt";
      partitions = {
        esp = {
          priority = 1;
          type = "EF00";
          size = "2G";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = if side == "a" then "/boot" else "/boot-alt";
            mountOptions = [
              "umask=0077"
              "nodev"
              "nosuid"
              "noexec"
              "nofail"
              "x-systemd.device-timeout=5s"
            ];
          };
        };
      }
      // lib.mapAttrs (name: volume: {
        inherit (volume) size;
        label = "gw-${side}-${name}";
        content = lib.mkIf (side == "b") {
          type = "btrfs";
          extraArgs = [
            "-L gw-${name}"
            "-d raid1"
            "-m raid1"
            "/dev/disk/by-partlabel/gw-a-${name}"
          ];
          subvolumes = lib.mapAttrs (_: mountpoint: {
            inherit mountpoint;
            mountOptions = [
              "noatime"
              "compress=zstd:1"
            ]
            ++ lib.optionals (name == "assets" || name == "logs") [
              "nodev"
              "nosuid"
              "noexec"
            ];
          }) volume.mounts;
        };
      }) volumes;
    };
  };

  # systemd normally hides incomplete Btrfs devices. Only release them
  # after allowing both AHCI ports to enumerate in the initrd.
  readyRule = ''
    SUBSYSTEM=="block", ENV{ID_FS_TYPE}=="btrfs", ENV{ID_FS_LABEL}=="gw-*", TEST=="/run/gateway-degraded", ENV{SYSTEMD_READY}="1"
  '';
in
{
  disko.devices.disk = {
    a = disk "a" "PHWA61830147240AGN";
    b = disk "b" "PHWA61830145240AGN";
  };

  # A partition path would make the second disk mandatory at every boot.
  fileSystems = lib.mkMerge (
    lib.mapAttrsToList (
      name: volume:
      lib.mapAttrs' (
        _: path:
        lib.nameValuePair path {
          device = lib.mkForce "/dev/disk/by-label/gw-${name}";
          options = [ "degraded" ] ++ lib.optional (name == "assets" || name == "logs") "nofail";
          neededForBoot = name == "state";
        }
      ) volume.mounts
    ) volumes
  );

  systemd.services.matchbox.unitConfig.RequiresMountsFor = "/var/lib/gateway";
  systemd.services.atftpd.unitConfig.RequiresMountsFor = "/var/lib/tftpboot";
  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
  };
  services.fstrim.enable = true;
  services.udev.extraRules = readyRule;
  boot.initrd.services.udev.rules = readyRule;
  boot.initrd.systemd.services.gateway-mirror = {
    wantedBy = [ "initrd.target" ];
    before = [ "sysroot.mount" ];
    after = [ "systemd-udev-trigger.service" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig.Type = "oneshot";
    script = ''
      for attempt in {1..15}; do
        if test -b /dev/disk/by-partlabel/gw-a-root && test -b /dev/disk/by-partlabel/gw-b-root; then
          exit 0
        fi
        sleep 1
      done
      echo "Gateway storage degraded: missing SSD" >&2
      touch /run/gateway-degraded
      udevadm trigger --subsystem-match=block --property-match=ID_BTRFS_READY=0
    '';
  };

  # The boot counter is on the ESP selected by firmware. systemd only
  # searches standard mountpoints unless we give it both paths explicitly.
  systemd.services.systemd-bless-boot = {
    after = [
      "boot.mount"
      "boot\\x2dalt.mount"
    ];
    serviceConfig.ExecStart = [
      ""
      "${config.systemd.package}/lib/systemd/systemd-bless-boot --path=/boot --path=/boot-alt good"
    ];
  };

  # Check both mounts before systemd-boot writes the first generation.
  system.preSwitchChecks.gateway-esps = ''
    for esp in /boot /boot-alt; do
      ${pkgs.util-linux}/bin/mountpoint -q "$esp" || {
        echo "Can't update gateway boot entries without $esp" >&2
        exit 1
      }
    done
  '';

  # Each ESP has its own random seed. Publish boot entries only after their
  # kernels and initrds are present. A missing ESP must fail an update.
  boot.loader.systemd-boot.extraInstallCommands = ''
    ${pkgs.util-linux}/bin/mountpoint -q /boot-alt
    if [[ -n "''${NIXOS_INSTALL_BOOTLOADER:-}" ]]; then
      ${config.systemd.package}/bin/bootctl --esp-path=/boot-alt install
    else
      ${config.systemd.package}/bin/bootctl --esp-path=/boot-alt --no-variables update
    fi
    ${pkgs.rsync}/bin/rsync -rc --delete-delay /boot/EFI/nixos/ /boot-alt/EFI/nixos/
    ${pkgs.rsync}/bin/rsync -rc --delete-delay --exclude=random-seed /boot/loader/ /boot-alt/loader/
  '';
}
