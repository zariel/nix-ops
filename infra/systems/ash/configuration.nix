{
  config,
  lib,
  pkgs,
  ...
}:
let
  network = import ../../../lib/network.nix;
  deploymentKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDoKtllnbPNdFQrL0LLsYx6c0mFKdmbmr4bBOIqBqO1c chris@gaming";
in
{
  networking.hostName = "ash";
  networking.useDHCP = false;

  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "ens* enp* eth*";
      address = [ "10.1.1.55/24" ];
      gateway = [ "10.1.1.1" ];
      dns = [ network.dnsVip ];
      domains = [ "cbannister.casa" ];
    };
  };

  services.qemuGuest.enable = true;

  users.users.chris.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];
  users.users.root.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];

  nixpkgs.config.allowUnfree = true;
  hardware.graphics.enable = true;
  services.xserver.videoDrivers = [ "nvidia" ];
  hardware.nvidia = {
    open = true;
    package = config.boot.kernelPackages.nvidiaPackages.stable;
    nvidiaSettings = false;
    nvidiaPersistenced = false;

    # NixOS's finegrained option requires PRIME offload; this GPU is headless.
    moduleParams.nvidia.NVreg_DynamicPowerManagement = "0x02";
  };

  # All GPU PCI functions must permit runtime suspend, including HDMI audio.
  services.udev.extraRules = ''
    ACTION=="bind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", TEST=="power/control", ATTR{power/control}="auto"
    ACTION=="unbind", SUBSYSTEM=="pci", ATTR{vendor}=="0x10de", TEST=="power/control", ATTR{power/control}="on"
  '';

  environment.systemPackages = with pkgs; [
    nvtop
  ];

  services.ollama = {
    enable = true;
    package = pkgs.ollama-cuda;
    host = "0.0.0.0";
    loadModels = [
      "qwen3:4b-instruct"
      "qwen3-vl:4b-instruct"
      "embeddinggemma:300m"
    ];
    environmentVariables = {
      OLLAMA_CONTEXT_LENGTH = "8192";
      OLLAMA_NUM_PARALLEL = "1";
      OLLAMA_MAX_LOADED_MODELS = "2";
      OLLAMA_KEEP_ALIVE = "5m";
    };
  };
}
