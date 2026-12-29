{ config, pkgs, ... }:
let
  home = config.home.homeDirectory;
in
{
  imports = [
    ./desktop/home.nix
    ./games/home.nix
  ];

  home.packages = with pkgs; [
    p7zip
    unrar
    obsidian
    mpv
    mkbrr
  ];

  programs = {
    ssh = {
      enable = true;
      enableDefaultConfig = false;

      settings = {
        "*".IdentityAgent = "${home}/.1password/agent.sock";

        "develop develop.cbannister.casa" = {
          HostName = "develop.cbannister.casa";
          User = "chris";
          ForwardAgent = true;
        };
      };
    };

    nh.osFlake = "${home}/infra/nix-ops/gaming#nixosConfigurations.gaming";
  };
}
