{ lib, ... }:
let
  network = import ../../../lib/network.nix;
  deploymentKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDoKtllnbPNdFQrL0LLsYx6c0mFKdmbmr4bBOIqBqO1c chris@gaming";
in
{
  networking = {
    hostName = "develop";
    firewall.enable = false;
    useDHCP = false;
  };

  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "ens* enp* eth*";
      address = [ "10.1.2.199/24" ];
      gateway = [ "10.1.2.1" ];
      dns = [ network.dnsVip ];
      domains = [ "cbannister.casa" ];
    };
  };
  services.resolved.enable = true;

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

  zramSwap.enable = true;

  users.users.chris = {
    # Terminal sessions and agents keep running between SSH logins.
    linger = true;
    openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];

  home-manager.users.chris.imports = [ ./home.nix ];

  sops.secrets.develop-github-key = {
    sopsFile = ../../../secrets/develop.yaml;
    key = "github_private_key";
    owner = "chris";
    mode = "0400";
  };

  # An unattended first connection cannot confirm the host key.
  programs.ssh.knownHosts."github.com".publicKey =
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

  # Remote terminal and agent tools ship prebuilt binaries.
  programs.nix-ld.enable = true;
}
