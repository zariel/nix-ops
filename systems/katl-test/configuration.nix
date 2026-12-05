{ lib, ... }:
let
  deploymentKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDoKtllnbPNdFQrL0LLsYx6c0mFKdmbmr4bBOIqBqO1c chris@gaming";
in
{
  networking.hostName = "katl-test";
  networking.firewall.enable = false;

  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
    "mitigations=off"
  ];
  systemd.services."serial-getty@ttyS0".enable = true;

  services.qemuGuest.enable = true;
  services.openssh.settings = {
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "prohibit-password";
  };

  users.users.chris = {
    extraGroups = [
      "libvirtd"
      "kvm"
    ];
    openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];

  virtualisation.libvirtd = {
    enable = true;
    qemu = {
      runAsRoot = true;
    };
  };
}
