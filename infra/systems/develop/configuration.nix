{
  lib,
  pkgs,
  ...
}:
let
  network = import ../../../lib/network.nix;
  deploymentKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDoKtllnbPNdFQrL0LLsYx6c0mFKdmbmr4bBOIqBqO1c chris@gaming";
in
{
  imports = [ ../../../roles/libvirt ];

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
    shell = pkgs.fish;
    # Terminal sessions and agents keep running between SSH logins.
    linger = true;
    extraGroups = [
      "libvirtd"
      "kvm"
    ];
    openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];

  # Remote terminal and agent tools ship prebuilt binaries.
  programs.nix-ld.enable = true;

  environment.systemPackages = with pkgs; [
    gh
    jujutsu
    ripgrep
    tmux
  ];

  virtualisation = {
    # mkosi builds run in a container.
    podman = {
      enable = true;
      dockerCompat = true;
      defaultNetwork.settings.dns_enabled = true;
    };
  };
}
