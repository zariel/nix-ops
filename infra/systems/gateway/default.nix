{ ... }:
{
  imports = [
    ./hardening.nix
    ./hardware.nix
    ./network.nix
    ./lifecycle.nix
    ./lifecycle-lint.nix
    ./high-availability.nix
    ./secrets.nix
    ./firewall.nix
    ./spamhaus.nix
    ./dhcp.nix
    ./services.nix
    ./looking-glass.nix
    ./apps.nix
    ./qos.nix
    ./critical-slice.nix
  ];
  networking.hostName = "gateway";
  networking.domain = "cbannister.casa";
  system.stateVersion = "26.05";
  # Updates are deliberate maintenance operations on the only router.
  system.autoUpgrade.enable = false;
  # deploy-rs adds a generation per deploy; prune those older than a month.
  # The current and booted generations are always kept.
  nix.gc = {
    automatic = true;
    dates = "weekly";
    options = "--delete-older-than 30d";
  };
  nix.optimise.automatic = true;
  # Flakes and deploy-rs supply nixpkgs; the box needs no channel or manuals.
  nix.channel.enable = false;
  documentation.enable = false;
}
