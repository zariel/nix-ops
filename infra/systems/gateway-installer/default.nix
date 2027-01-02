# Offline installer for the gateway. The gateway is the network's only WAN
# path, so when it is down nothing can fetch from a binary cache: the ISO carries
# the complete gateway system closure and installs it without network access.
{
  lib,
  pkgs,
  gatewayConfig,
  ...
}:
let
  gatewaySystem = gatewayConfig.system.build.toplevel;
  targets = map (disk: disk.device) (builtins.attrValues gatewayConfig.disko.devices.disk);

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

  environment.systemPackages = [
    pkgs.partclone
    pkgs.pv
    pkgs.zstd
    (pkgs.writeShellApplication {
      name = "install-gateway";
      runtimeInputs = [
        pkgs.age
        pkgs.diffutils
        pkgs.gnutar
        pkgs.util-linux
        pkgs.openssh
        pkgs.ssh-to-age
      ];
      runtimeEnv = {
        DISKO = gatewayConfig.system.build.diskoScript;
        TARGETS = lib.concatStringsSep "\n" targets;
        RECIPIENT = recipient;
      };
      text = builtins.readFile ./install-gateway;
    })
  ];

  networking.hostName = lib.mkForce "gateway-installer";
}
