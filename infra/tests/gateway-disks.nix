{
  nixpkgs,
  pkgs,
  gateway,
}:
let
  target = gateway.extendModules {
    modules = [
      {
        systemd.services."serial-getty@ttyS0".enable = false;
        # This VM has no NICs. Exercise the real boot counter after a
        # simulated readiness signal. The network checks use gateway-system.
        systemd.services.gateway-boot-ready.script = nixpkgs.lib.mkForce "true";
        systemd.services.disk-probe = {
          wantedBy = [ "multi-user.target" ];
          unitConfig.OnFailure = "poweroff.target";
          after = [
            "local-fs.target"
            "systemd-bless-boot.service"
            "boot.mount"
            "boot\\x2dalt.mount"
            "var-lib-gateway.mount"
            "var-lib-tftpboot.mount"
          ];
          path = [
            pkgs.btrfs-progs
            pkgs.util-linux
            pkgs.gnugrep
          ];
          serviceConfig = {
            Type = "oneshot";
            StandardOutput = "tty";
            TTYPath = "/dev/ttyS0";
          };
          script = ''
            set -ex
            findmnt -t btrfs,vfat
            for path in / /var/lib /var/log /var/lib/gateway /var/lib/tftpboot /nix; do
              test "$(findmnt -n -o FSTYPE -M "$path")" = btrfs
              grep -Fx "$path" "$path/.disk-probe"
              btrfs filesystem df "$path" | grep '^Data, RAID1:'
              btrfs filesystem df "$path" | grep '^Metadata, RAID1:'
              btrfs filesystem show "$path"
              touch "$path/.writable"
            done
            for esp in /boot /boot-alt; do
              if mountpoint -q "$esp"; then
                test -s "$esp/EFI/BOOT/BOOTX64.EFI"
                echo "ESP ready $esp"
              fi
            done
            systemctl is-active systemd-bless-boot.service
            journalctl -b -u systemd-bless-boot.service --no-pager
            ls /boot*/loader/entries/
            # An entry with a remaining +tries suffix was never blessed.
            printf '%s\n' /boot*/loader/entries/nixos-*.conf | grep -v '+'
            echo "GATEWAY-DISKS-PASS"
            systemctl poweroff
          '';
        };
      }
    ];
  };
  build = target.config.system.build;
  installer = nixpkgs.lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      (nixpkgs + "/nixos/modules/virtualisation/qemu-vm.nix")
      ({ lib, ... }: {
        system.stateVersion = "26.05";
        networking.hostName = "disk-lab";
        boot.kernelModules = [
          "ahci"
          "sd_mod"
          "btrfs"
        ];
        virtualisation = {
          graphics = false;
          useEFIBoot = true;
          cores = 4;
          memorySize = 5120;
          diskImage = null;
          additionalPaths = [ build.toplevel ];
          qemu.networkingOptions = lib.mkForce [ ];
        };
        systemd.services."serial-getty@ttyS0".enable = false;
        systemd.services.install-lab = {
          wantedBy = [ "multi-user.target" ];
          unitConfig.OnFailure = "poweroff.target";
          after = [
            "nix-daemon.socket"
            "local-fs.target"
          ];
          path = [
            pkgs.util-linux
            pkgs.btrfs-progs
            pkgs.nixos-install-tools
          ];
          serviceConfig = {
            Type = "oneshot";
            StandardOutput = "tty";
            TTYPath = "/dev/ttyS0";
          };
          script = ''
            set -ex
            test "$(systemd-detect-virt)" = qemu || test "$(systemd-detect-virt)" = kvm
            udevadm settle
            ls -l /dev/disk/by-id/
            ${build.diskoScript}
            export PATH=/run/current-system/sw/bin:$PATH
            nixos-install --no-channel-copy --no-root-passwd --system ${build.toplevel}
            for path in / /var/lib /var/log /var/lib/gateway /var/lib/tftpboot /nix; do
              echo "$path" > "/mnt$path/.disk-probe"
            done
            sync
            diff -r /mnt/boot/EFI/nixos /mnt/boot-alt/EFI/nixos
            diff -r /mnt/boot/loader/entries /mnt/boot-alt/loader/entries
            umount -R /mnt
            echo "GATEWAY-INSTALLED"
            systemctl poweroff
          '';
        };
      })
    ];
  };
in
pkgs.runCommand "gateway-disk-lab" { } ''
  mkdir -p $out
  ln -s ${installer.config.system.build.vm}/bin $out/bin
  ln -s ${pkgs.qemu_kvm}/bin/qemu-system-x86_64 $out/
  ln -s ${pkgs.OVMF.fd}/FV/OVMF_{CODE,VARS}.fd $out/
''
