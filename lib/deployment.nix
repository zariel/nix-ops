{
  nixpkgs,
  deploy-rs,
  sops-nix,
  systemsDir,
  nixosConfigurations,
}:
{
  mkSystem =
    {
      name,
      extraModules ? [ ],
    }:
    nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ../roles/base
        sops-nix.nixosModules.sops
        (systemsDir + "/${name}")
      ]
      ++ extraModules;
    };

  mkDeploy =
    { name, addr }:
    {
      hostname = addr;
      profiles.system = {
        sshUser = "chris";
        user = "root";
        path = deploy-rs.lib.x86_64-linux.activate.nixos nixosConfigurations.${name};

        # Extended timeouts for routing convergence during deployments
        activationTimeout = 300; # 5 minutes (allows for BGP convergence)
        confirmTimeout = 45; # 45 seconds (slightly longer than default 30s)

        # Enable automatic rollback on failure
        magicRollback = true;
        autoRollback = true;
      };
    };
}
