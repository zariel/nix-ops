# A host that Katl and the other repositories are developed on: chris's home,
# the coding agents, and what VM tests and image builds need.
{ pkgs, ... }:
let
  inputs = import ./inputs.nix;
in
{
  imports = [
    inputs.home-manager.nixosModules.home-manager
    ./agents
    ./libvirt.nix
  ];

  # mkosi builds run in a container.
  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
    defaultNetwork.settings.dns_enabled = true;
  };

  users.users.chris = {
    shell = pkgs.fish;
    extraGroups = [
      "kvm"
      "libvirtd"
    ];
  };

  environment.systemPackages = with pkgs; [
    go
    qemu_kvm
  ];

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    users.chris.imports = [
      ../../homes/chris
      ./home.nix
    ];
    extraSpecialArgs = {
      llmAgentPackages = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
      inherit (inputs)
        codex-cli-nix
        janestreet-agent-skills
        katl
        ;
    };
  };
}
