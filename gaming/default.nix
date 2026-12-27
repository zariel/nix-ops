{
  imports = [
    ./network.nix
    ./system
    ./hardware
    ./desktop
    ./games
    ./agents
    ./local-ai
  ];

  networking = {
    hostName = "gaming";
    firewall.enable = false;
  };

  time.timeZone = "Europe/London";

  # Select internationalisation properties.
  i18n = {
    defaultLocale = "en_GB.UTF-8";
    extraLocaleSettings = {
      LC_ADDRESS = "en_GB.UTF-8";
      LC_IDENTIFICATION = "en_GB.UTF-8";
      LC_MEASUREMENT = "en_GB.UTF-8";
      LC_MONETARY = "en_GB.UTF-8";
      LC_NAME = "en_GB.UTF-8";
      LC_NUMERIC = "en_GB.UTF-8";
      LC_PAPER = "en_GB.UTF-8";
      LC_TELEPHONE = "en_GB.UTF-8";
      LC_TIME = "en_GB.UTF-8";
    };
  };

  home-manager.backupFileExtension = "backup";

  system.stateVersion = "25.05";
}
