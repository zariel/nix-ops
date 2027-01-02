# Offline installer for the gateway. The gateway is the network's only WAN
# path, so when it is down nothing can fetch from a binary cache: the ISO carries
# the complete gateway system closure and installs it without network access.
{
  lib,
  pkgs,
  gatewaySystem,
  ...
}:
let
  # The gateway's SSH host key is also its sops age identity.
  recipient = lib.head (
    lib.concatMap (line: lib.defaultTo [ ] (builtins.match " *- &gateway (age1[a-z0-9]+)" line)) (
      lib.splitString "\n" (builtins.readFile ../../../.sops.yaml)
    )
  );
in
{
  imports = [ ../gateway/rescue-link.nix ];

  isoImage.storeContents = [ gatewaySystem ];
  # Larger and faster to build than the default xz; an installer is rebuilt
  # often and written to USB rather than downloaded.
  isoImage.squashfsCompression = "zstd -Xcompression-level 6";

  # Same consoles as the installed gateway: PiKVM on tty0, the Avocent on COM1.
  boot.kernelParams = [
    "console=ttyS0,115200"
    "console=tty0"
  ];

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINiFPVXT03FdYS3BKuqNmgplaGrzNc6i++77vCI2AJ8c id_ed25519"
  ];
  services.openssh.settings.PermitRootLogin = "prohibit-password";

  networking.networkmanager.enable = lib.mkForce false;
  networking.useDHCP = false;
  systemd.network = {
    enable = true;
    wait-online.enable = false;
  };

  environment.etc."gateway-system".text = "${gatewaySystem}\n";

  # Mount the complete disko layout below /mnt first. See
  # docs/gateway.md "Installation and state transfer".
  environment.systemPackages = [
    pkgs.partclone
    pkgs.pv
    pkgs.zstd
    (pkgs.writeShellApplication {
      name = "install-gateway";
      runtimeInputs = [
        pkgs.openssh
        pkgs.ssh-to-age
      ];
      text = ''
        system=$(cat /etc/gateway-system)
        # Even mounts optional during degraded boots are required for a fresh
        # install. Otherwise staged state may be hidden under a later mount.
        mounts=$(findmnt --fstab --tab-file "$system/etc/fstab" --raw --noheadings --output TARGET)
        for path in $mounts; do
          mountpoint -q "/mnt$path" || { echo "missing mount /mnt$path" >&2; exit 1; }
        done
        # Without the VyOS host key no secret decrypts, including WireGuard's.
        key=/mnt/etc/ssh/ssh_host_ed25519_key
        if [[ ! -f $key || $(stat -c %u:%a "$key") != 0:600 ]]; then
          echo "copy the VyOS host key to $key, owned by root with mode 0600" >&2
          exit 1
        fi
        if [[ $(ssh-keygen -y -f "$key" | ssh-to-age) != ${recipient} ]]; then
          echo "$key is not the gateway's sops identity ${recipient}" >&2
          exit 1
        fi
        exec nixos-install --system "$system" --no-root-passwd --no-channel-copy "$@"
      '';
    })
  ];

  networking.hostName = lib.mkForce "gateway-installer";
}
