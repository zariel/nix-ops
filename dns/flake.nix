{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  };

  outputs =
    {
      self,
      nixpkgs,
      deploy-rs,
      sops-nix,
      ...
    }:
    let
      inherit
        (import ../lib/deployment.nix {
          inherit nixpkgs deploy-rs sops-nix;
          inherit (self) nixosConfigurations;
          systemsDir = ./systems;
        })
        mkSystem
        mkDeploy
        ;
    in
    {
      nixosConfigurations = {
        dns1 = mkSystem {
          name = "dns1";
          extraModules = [
            ../roles/server
            ./vpn.nix
          ];
        };
        dns2 = mkSystem {
          name = "dns2";
          extraModules = [
            ../roles/server
            ./vpn.nix
          ];
        };
        dns3 = mkSystem {
          name = "dns3";
          extraModules = [
            ../roles/server
            ./vpn.nix
          ];
        };
      };

      deploy.nodes = {
        dns1 = mkDeploy {
          name = "dns1";
          addr = "10.254.53.0";
        };
        dns2 = mkDeploy {
          name = "dns2";
          addr = "10.254.53.2";
        };
        dns3 = mkDeploy {
          name = "dns3";
          addr = "10.254.53.4";
        };
      };

      checks.x86_64-linux = deploy-rs.lib.x86_64-linux.deployChecks self.deploy // {
        dns-vip = import ./tests/dns-vip.nix { pkgs = nixpkgs.legacyPackages.x86_64-linux; };
      };
    };
}
