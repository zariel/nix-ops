# Offline gateway cutover

Keep VyOS on its original Samsung SSD. Power down and disconnect it before
installing the two Intel SSDs. The installer runs from USB and needs no SSH
connection, WAN or second computer. Booting the USB never erases a disk.

## Prepare the desktop

Use a checkout matching published main and a new private directory outside
any checkout or synced folder. Leave room for the boot assets, the encrypted
archive and the finished ISO. Keep the kit's Nix store links in place.

    infra/cutover/00-prepare "$HOME/gateway-window"
    cd "$HOME/gateway-window"

Preparation needs WAN. It builds the system, installer and tools, runs the
VM checks and tests the ISC converters from
`~/.local/state/gateway-handoff/lease-conversion`. To repeat the conversion
checks offline, run `./test-offline`.

Verify the SSH host keys for vyos@gateway and chris@10.254.254.2. Confirm
the desktop has Trusted and OOB access and that PiKVM and Avocent port 2
show the console. Check your independent backup and freeze gateway changes.

## Make the USB while VyOS is still running

    ./01-stage
    ./02-image
    lsblk -o NAME,TRAN,SIZE,MODEL,SERIAL,MOUNTPOINTS
    ls -l /dev/disk/by-id/usb-*

Staging checks VRRP, NAT rule 305 and DNS. It saves the configuration and
firmware entries on the desktop. The encrypted archive contains the SSH
host key that unlocks SOPS, TFTP files, Matchbox data and converted DHCP
leases. Choose a strong passphrase in `02-image` and keep it available
offline. The ISO itself boots without a password.

Unmount the USB stick's partitions. Substitute the whole stick's by-id
path below. This erases the stick and compares the written bytes to the ISO.

    ./03-usb /dev/disk/by-id/usb-REPLACE_ME

Shut down VyOS promptly after verification. Leases issued after staging
are absent from the archive. If delayed, rerun all three steps.
Keep the kit private because the desktop copy includes plaintext secrets.

## Install over serial

1. With power off, remove the Samsung and install both Intel SSDs.
   Boot the USB in UEFI mode. From the desktop run `./04-failover` and
   confirm Beefchunk learns both /24s from trusted-backup.
2. On COM1 at 115200 baud or PiKVM, run the following command.

       sudo install-gateway --usb

3. Check the displayed serials against the physical labels and
   [disk configuration](../systems/gateway/disk-config.nix). Enter the
   passphrase. The archive must fit in the installer's free /run space.
   Check that both targets are correct before typing `ERASE BOTH`.
   This repartitions both disks and installs the embedded system.
4. Wait for confirmation that the staged files and both boot partitions
   verified. Run `sudo poweroff`, remove the USB and boot an Intel disk.

## Verify from the desktop

Wait for the WAN lease and VRRP takeover, then run `./05-check`. Compare
the Kea log with the expected lease count. Check both ESPs, RAID1, bond
members, MTUs, watchdog, WAN, both VRRP addresses and core BGP against
bgp.before. Verify the single 10.5.0.0/26 origin on Beefchunk. Allow up to
180 seconds for an old session to expire.

Renew a client. Run `./06-dns NAME IP` with its fully qualified DHCP name
and IPv4 address. Retry after replication if necessary.

Before the 11:00 decision, test Trusted internet, DHCP on every VLAN,
WireGuard off Wi-Fi, BIOS and UEFI network boot, iPXE, mDNS, Roon, UniFi,
Thread and Matter, torrent forwarding, Guest and AV isolation and CAKE under
load. Record results and workarounds. WAN IPv6 remains off. The operator
makes the go or rollback decision.

## Rollback

Power off, disconnect both Intel drives and reconnect only the original
Samsung. Boot VyOS. If firmware dropped its entry, use the saved efi.before
to identify the original partition UUID and loader in the firmware's boot
menu. Never run the installer on the VyOS disk.

Wait for the 180-second VRRP preemption delay and run ./91-check-vyos.
The restored disk includes VyOS's original DHCP database. Clients with
newer Kea leases may need to request an address again. Check public DDNS
after five minutes. Renew a client and run ./06-dns NAME IP vyos.

If a secondary still has a higher serial, renewing an unchanged lease may
leave the serial unchanged too. Confirm that VyOS is serving the restored
zone at 10.5.0.53 and that its records are the ones you want to keep.
On each affected DNS secondary, run the following for each reported DHCP
zone, replacing ZONE with its name. This replaces the newer secondary copy.

    sudo rndc -k /etc/bind/rndc.key retransfer -force ZONE

Rerun ./06-dns NAME IP vyos and verify all nine serials and both records.

Keep the original disk and backup private for at least a month. After
acceptance, remove temporary staging copies and loose lease files. Rotate
the host key and rekey the files listed in secret-files before retiring
the rollback copy.
