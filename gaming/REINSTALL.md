# Reinstall gaming onto Btrfs

This moves `gaming` from its ext4 root to the Btrfs layout in `disk-config.nix`. A USB installer image does the backup and the install, so nothing on the old system runs while it is backed up. The installer image carries this runbook at `/etc/gaming-reinstall/REINSTALL.md`.

The work happens in three places:

1. **On the old system:** `gaming-reinstall-prepare` builds the new system and copies it to the NAS.
2. **From the USB:** `gaming-reinstall backup` archives the old root, mounted read-only, to the NAS and verifies the archives.
3. **From the USB:** `gaming-reinstall install` erases the disk, installs the prepared system and restores the backup into it.

Both USB steps take hours: the backup writes and then reads back about 2.6 TB, and the install hashes the archives once before erasing anything and reads them again to restore.

## What the reinstall keeps

The backup restores these exactly, with numeric ownership, ACLs and extended attributes:

- `/home` and `/srv/steam-library`. Each user's `.cache` and `.local/cache` are left out.
- `/root`, `/etc/shadow` with your login password, the SSH host key, which decrypts the SOPS secrets, and `/etc/machine-id`, from which the bond takes its MAC address and the IPv6 address.
- `/var/lib/nixos`, so users and groups keep their IDs, and `/var/lib/{libvirt,qemu,swtpm-localca,bluetooth,containers}`.

Everything else under `/var` and `/etc` starts fresh, as do the swapfile, which moves to `/swap/swapfile`, and the Nix store, which holds only the new system.

## 1. Prepare on the old system

Use the `gaming-btrfs` revision, rebased onto the current `main`. The Nix store path the installer installs is the one this step builds, so a later change needs this step again (but no new USB stick).

```bash
cd ~/infra/nix-ops
jj git fetch
jj rebase -b gaming-btrfs -d main@origin
jj new gaming-btrfs
nix run ./gaming#gaming-reinstall-prepare
```

It ends with `Prepared the reinstall of /nix/store/…-nixos-system-gaming-… (source <commit>)`. It refuses a working copy with changes, because the installed system must match a commit.

Do not activate this revision on the old system with `nixos-rebuild`, `nh os` or deploy-rs. A pre-switch check refuses while `/` is not Btrfs, because the old disk has no Btrfs root and the next boot would fail.

Then shut down normally (`systemctl poweroff`). The backup checks the unmounted ext4 filesystem for a clean state and mounts it read-only with journal replay disabled.

## 2. Boot the USB stick

Plug in the SanDisk stick and choose its UEFI entry in the firmware boot menu. The installer logs in as `nixos`.

The network comes up by itself as `gaming` (`10.1.2.16` on `bond0`, from the same configuration as the installed system). Check it:

```bash
ip -br addr show bond0
ip route get 10.254.1.101
```

From another machine you can also follow along with `ssh root@10.1.2.16`. The installer has its own SSH host key, so SSH will warn that it changed.

## 3. Back up

```bash
sudo gaming-reinstall backup
```

It mounts the old root read-only at `/mnt/old-root`, mounts the NAS at `/run/gaming-reinstall`, writes the home, Steam and system archives in parallel, reads each one back to compare with the source and its checksum, and ends with `Verified backup /run/gaming-reinstall/archives/run-…`.

The backup changes nothing on the disk. If it fails, it names the archive and the log in the run directory. You can rerun it, or remove the stick and boot the old system as before.

## 4. Install

```bash
sudo gaming-reinstall install
```

It selects the newest backup attempt and stops if that attempt did not pass verification. To deliberately restore an older verified run, pass its directory to `gaming-reinstall install`. The installer then:

1. hashes all three required archives and compares the results with the verified manifest, then reads and verifies the full system and Disko closures from the NAS cache,
2. prints the backup, the system and its source commit, and the disks, and asks you to type `ERASE`,
3. partitions and formats the Samsung NVMe (serial `S46FNA0N900402`) and mounts it at `/mnt`,
4. restores the system state, including the SSH host key, whose fingerprint it prints,
5. copies the prepared system from the NAS and runs `nixos-install`,
6. restores `/home` and `/srv/steam-library`, and ends with `Reinstall finished`.

Nothing changes on the disk before you type `ERASE`. If a later step fails, run `sudo gaming-reinstall install` again: it erases the disk and starts over from the same backup.

Then remove the stick and reboot.

```bash
reboot
```

## 5. Check the new system

```bash
findmnt -no SOURCE,FSTYPE /                    # btrfs
swapon --show                                  # /swap/swapfile and zram
getent group steam                             # gid 982
ls -ld /home/chris /srv/steam-library
sudo test -s /var/lib/nix-remote-builder/id_ed25519 && echo "SOPS secrets decrypted"
ip -br link show bond0                         # 92:ed:0c:bd:10:d4
```

Hibernate once with `systemctl hibernate` to check that it resumes from the Btrfs swapfile.

Then land the branch, so that `main` builds the Btrfs system:

```bash
cd ~/infra/nix-ops
jj git fetch
jj rebase -b gaming-btrfs -d main@origin
jj bookmark set main -r gaming-btrfs
jj git push -b main
```

When the new system has run for a while, delete the old backups under `/mnt/bighorse/backups/gaming-reinstall` on the NAS.

## Rebuild the USB stick

Rebuild and rewrite the stick when its contents change. The image embeds this runbook, the reinstall command and its runtime dependencies from `reinstall/scripts.nix`, and the installer configuration from `reinstall/installer.nix` and `network.nix`. Changes to pinned packages can also change the image.

```bash
nix build ./gaming#gaming-installer-iso
sudo dd if="$(echo result/iso/*.iso)" bs=4M conv=fsync status=progress \
  of=/dev/disk/by-id/usb-USB_SanDisk_3.2Gen1_01019a802f2c22b8a03e264832b3e4cf0b596784eb62166d94ee25929e3da5c2752600000000000000000000a8ec12570012760081558107af30e446-0:0
```
