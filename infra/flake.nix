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
            ./systems/${name}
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
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.${name};

            # Extended timeouts for routing convergence during deployments
            activationTimeout = 300; # 5 minutes (allows for BGP convergence)
            confirmTimeout = 45; # 45 seconds (slightly longer than default 30s)

            # Enable automatic rollback on failure
            magicRollback = true;
            autoRollback = true;
          };
        };
    in
    {
      formatter = forAllSystems (system: treefmtEval.${system}.config.build.wrapper);

      devShells = forAllSystems (system: {
        default =
          let
            pkgs = import nixpkgs { inherit system; };
          in
          pkgs.mkShell {
            packages = [
              deploy-rs.packages.${system}.deploy-rs
              pkgs.nixos-anywhere
            ];
          };
      });

      nixosConfigurations = {
        trusted-backup = mkSystem { name = "trusted-backup"; };
        dns1 = mkSystem {
          name = "dns1";
          extraModules = [ ../roles/server ];
        };
        dns2 = mkSystem {
          name = "dns2";
          extraModules = [ ../roles/server ];
        };
        dns3 = mkSystem {
          name = "dns3";
          extraModules = [ ../roles/server ];
        };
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

      checks = forAllSystems (
        system:
        {
          formatting = treefmtEval.${system}.config.build.check ../.;
        }
        // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") (
          deploy-rs.lib.x86_64-linux.deployChecks self.deploy
          // {
            dns-vip = import ./tests/dns-vip.nix {
              pkgs = import nixpkgs { inherit system; };
            };
          }
        )
      );
    };
}
