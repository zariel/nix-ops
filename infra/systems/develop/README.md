# develop

`develop` is a Katl development host. It runs Katl's image builds and nested
libvirt VM tests so that they don't compete with the desktop for CPU. It is VM
102 on `pve`, on the trusted VLAN, with the static address `10.1.2.199`. The
gateway also reserves that address for its MAC address, so the installer gets the
same one over DHCP.

The development setup is `roles/dev` on top of Chris's home in `roles/home`, and
`gaming` uses both too. Each host pins its own agent versions, so update this
one's with:

```sh
nix flake update --flake ./infra home-manager llm-agents codex-cli-nix katl
```

Logins are not managed here: sign in to `gh`, Claude Code and Codex on the host.
The Katl queue watcher starts once the agents' GitHub configuration exists in
`~/.local/state/katl-dev/gh-agents`.

Git reaches GitHub over SSH with this host's own key, so agents can push and pull
while nobody is logged in. The key has no passphrase and can write to every
repository the account can. It is stored in `secrets/develop.yaml`, which the host
decrypts with its SSH host key. A reinstall generates a new host key, so replace
the `develop` recipient in `.sops.yaml` with its age key, then re-encrypt the file
on `gaming` and deploy:

```sh
ssh-keyscan -t ed25519 10.1.2.199 | nix run nixpkgs#ssh-to-age
sops updatekeys secrets/develop.yaml
```

## Hypervisor settings

The guest needs `cpu: host` for nested KVM. Its CPU weight is half the default,
so that the DNS and NAS guests on the same host win contended CPU time.

`pve` has no swap, and the NAS guest is the largest process on it, so an
overcommitted host would kill the NAS first. `/etc/modprobe.d/zfs.conf` caps the
ZFS ARC at 4 GiB to make room for this guest's 64 GiB. Count every guest's memory
and the ARC before giving any guest more.

The disk is a thin 1 TiB volume. `pve`'s ZFS storage reserves the full size of
each new volume, so the reservation is removed after creation. `discard=on` and
the guest's bcachefs discards then return freed space to the pool, which makes
shrinking the disk unnecessary. The disk is excluded from backups, because the
backup jobs cover every guest and would copy build and test churn every two
hours. Push any work that must survive the loss of this disk.

```sh
qm create 102 --name develop --ostype l26 --machine q35 --bios ovmf \
  --cpu host --cores 16 --cpuunits 50 --memory 65536 --balloon 0 \
  --scsihw virtio-scsi-single \
  --scsi0 data:1024,discard=on,iothread=1,ssd=1,backup=0 \
  --efidisk0 vmdata:1,efitype=4m \
  --net0 virtio=BC:24:11:96:33:04,bridge=vmbr1,tag=20,queues=8 \
  --ide2 zfs-isos:iso/<installer>.iso,media=cdrom \
  --boot 'order=scsi0;ide2' --agent 1 --serial0 socket \
  --rng0 source=/dev/urandom --onboot 1
zfs set refreservation=none data/<scsi0 volume>
```

To grow the disk, run `qm resize 102 scsi0 <size>` on `pve`, then grow the
partition and run `bcachefs device resize` on it in the guest.

## Snapshots

`/home/chris` is its own bcachefs subvolume, so it can be snapshotted and
restored separately from the system:

```sh
sudo bcachefs subvolume snapshot -r /home/chris /home/chris-<date>
```

Snapshots share the disk with the original, so they are not backups.

bcachefs keeps up to 4% of the filesystem, about 40 GiB, undiscarded for journal
rewind. The volume on `pve` can therefore stay that much larger than the data in
the guest.

## Install

Mainline kernels no longer include bcachefs, so the installer needs the module
too. Boot a NixOS ISO built with `boot.supportedFilesystems.bcachefs = true` from
this flake's nixpkgs and with an SSH key for root. Then install from the
repository root.
**This erases `/dev/sda` on the target.**

```sh
nix develop -c nixos-anywhere --flake ./infra#develop --target-host root@10.1.2.199
```

Deploy later changes with `nix develop -c deploy ./infra#develop`.
