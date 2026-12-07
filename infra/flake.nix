{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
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
      disko,
      treefmt-nix,
      sops-nix,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-darwin"
      ];

      treefmtEval = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        treefmt-nix.lib.evalModule pkgs ../treefmt.nix
      );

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
      formatter = forAllSystems (system: treefmtEval.${system}.config.build.wrapper);

      nixosConfigurations = {
        trusted-backup = mkSystem { name = "trusted-backup"; };
        builder = mkSystem {
          name = "builder";
          extraModules = [ ../roles/server ];
        };
        ash = mkSystem {
          name = "ash";
          extraModules = [
            ../roles/server
            disko.nixosModules.disko
          ];
        };
        katl-test = mkSystem {
          name = "katl-test";
          extraModules = [ disko.nixosModules.disko ];
        };
      };

      deploy.nodes = {
        trusted-backup = mkDeploy {
          name = "trusted-backup";
          addr = "10.254.254.2";
        };
        ash = mkDeploy {
          name = "ash";
          addr = "10.1.1.55";
        };
        builder = mkDeploy {
          name = "builder";
          addr = "10.1.1.155";
        };
      };

      checks = forAllSystems (
        system:
        {
          formatting = treefmtEval.${system}.config.build.check ../.;
        }
        // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") (
          deploy-rs.lib.x86_64-linux.deployChecks self.deploy
        )
      );
    };
}
