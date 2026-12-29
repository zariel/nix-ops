# A host that Katl and the other repositories are developed on: chris's home,
# the coding agents, and what VM tests and image builds need.
#
# The importing flake passes its own inputs, so each host pins agent versions in
# its own lock file.
{
  home-manager,
  llm-agents,
  codex-cli-nix,
  janestreet-agent-skills,
  katl,
  ...
}:
{ pkgs, ... }:
{
  imports = [
    home-manager.nixosModules.home-manager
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
      llmAgentPackages = llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
      inherit
        codex-cli-nix
        janestreet-agent-skills
        katl
        ;
    };
  };
}
