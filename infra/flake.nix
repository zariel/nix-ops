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

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
        in
        nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          routerctl = pkgs.callPackage ../packages/routerctl/package.nix { };
        }
        // nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
          gateway-installer = self.nixosConfigurations.gateway-installer.config.system.build.isoImage;
        }
      );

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
        gateway = mkSystem {
          name = "gateway";
          extraModules = [ disko.nixosModules.disko ];
        };
        gateway-installer = nixpkgs.lib.nixosSystem {
          system = "x86_64-linux";
          specialArgs.gatewaySystem = self.nixosConfigurations.gateway.config.system.build.toplevel;
          modules = [
            "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
            ./systems/gateway-installer
          ];
        };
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
        gateway = mkDeploy {
          name = "gateway";
          # On-link from trusted whichever gateway holds the VIPs.
          addr = "10.1.2.5";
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
            dns-vip = import ./tests/dns-vip.nix { pkgs = import nixpkgs { inherit system; }; };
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
