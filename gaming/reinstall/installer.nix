# The USB image that backs up the gaming PC and reinstalls it. It takes the PC's
# network configuration, so it has the address the NAS export accepts.
{
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  scripts = import ./scripts.nix { inherit pkgs; };
in
{
  imports = [
    (modulesPath + "/installer/cd-dvd/installation-cd-minimal.nix")
    ../network.nix
  ];

  networking = {
    hostName = "gaming-installer";
    # The installer profile enables NetworkManager; network.nix configures systemd-networkd instead.
    networkmanager.enable = lib.mkForce false;
  };

  console.keyMap = "uk";
  boot.supportedFilesystems.nfs = true;

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  users.users.root.openssh.authorizedKeys.keys = import ../../lib/admin-ssh-keys.nix;

  environment = {
    systemPackages = [ scripts.gaming-reinstall ];
    etc."gaming-reinstall/REINSTALL.md".source = ../REINSTALL.md;
  };

  services.getty.helpLine = lib.mkAfter ''

    Gaming reinstall runbook: less /etc/gaming-reinstall/REINSTALL.md
  '';

  isoImage.squashfsCompression = "zstd -Xcompression-level 6";
}
