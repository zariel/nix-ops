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

    # roles/home and roles/dev, for develop.
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    rex = {
      url = "https://pkgs.superlogical.com/rex/nix/stable.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents.url = "github:numtide/llm-agents.nix";
    codex-cli-nix = {
      url = "github:sadjow/codex-cli-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    janestreet-agent-skills = {
      url = "github:janestreet/agent_skills";
      flake = false;
    };
    katl = {
      url = "github:katl-dev/katl";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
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

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          routerctl = pkgs.callPackage ../packages/routerctl/package.nix { };
        }
        // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
          gateway-disks = import ./tests/gateway-disks.nix {
            inherit nixpkgs pkgs;
            gateway = self.nixosConfigurations.gateway;
          };
          gateway-cutover-tools = import ./cutover/tools.nix { inherit pkgs; };
          gateway-installer = self.nixosConfigurations.gateway-installer.config.system.build.isoImage;
        }
      );

      nixosConfigurations = {
        trusted-backup = mkSystem { name = "trusted-backup"; };
        gateway = mkSystem {
          name = "gateway";
          extraModules = [ disko.nixosModules.disko ];
        };
        gateway-installer = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs.gatewayConfig = self.nixosConfigurations.gateway.config;
          modules = [
            "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
            ./systems/gateway-installer
          ];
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
        develop = mkSystem {
          name = "develop";
          extraModules = [
            disko.nixosModules.disko
            (import ../roles/home inputs)
            (import ../roles/dev inputs)
            { home-manager.users.chris.imports = [ inputs.rex.homeManagerModules.default ]; }
          ];
        };
      };

      deploy.nodes = {
        trusted-backup = mkDeploy {
          name = "trusted-backup";
          addr = "10.254.254.2";
        };
        gateway = mkDeploy {
          name = "gateway";
          # On-link from trusted whichever gateway holds the VIPs.
          addr = "10.1.2.5";
        };
        ash = mkDeploy {
          name = "ash";
          addr = "10.1.1.55";
        };
        develop = mkDeploy {
          name = "develop";
          addr = "10.1.2.199";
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
          // {
            dhcp-dns = import ./tests/dhcp-dns.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway = import ./tests/gateway.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-hardening = import ./tests/gateway-hardening.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-deploy = import ./tests/gateway-deploy.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-lifecycle-lint =
              let
                pkgs = import nixpkgs { inherit system; };
                failed = builtins.filter (a: !a.assertion) self.nixosConfigurations.gateway.config.assertions;
              in
              pkgs.runCommand "gateway-lifecycle-lint" { } (
                if failed != [ ] then
                  throw "gateway-lifecycle-lint failed:\n${
                    nixpkgs.lib.concatMapStringsSep "\n" (a: a.message) failed
                  }"
                else
                  "touch $out"
              );
            gateway-wan-guard = import ./tests/gateway-wan-guard.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-coldboot = import ./tests/gateway-coldboot.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-lifecycle = import ./tests/gateway-lifecycle.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-failclosed = import ./tests/gateway-failclosed.nix {
              pkgs = import nixpkgs { inherit system; };
              sopsModule = sops-nix.nixosModules.sops;
            };
            gateway-firewall = import ./tests/gateway-firewall.nix {
              pkgs = import nixpkgs { inherit system; };
            };
            gateway-migration = import ./tests/gateway-migration.nix {
              pkgs = import nixpkgs { inherit system; };
            };
            gateway-looking-glass = import ./tests/gateway-looking-glass.nix {
              pkgs = import nixpkgs { inherit system; };
            };
            gateway-spamhaus = import ./tests/gateway-spamhaus.nix {
              pkgs = import nixpkgs { inherit system; };
            };
            gateway-apps = import ./tests/gateway-apps.nix {
              pkgs = import nixpkgs { inherit system; };
            };
          }
        )
      );
    };
}
