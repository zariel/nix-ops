{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nixpkgs-discord.url = "github:NixOS/nixpkgs/7bdf9f80aae7d213a657a1ff4601c12a9c57a143";

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      # inputs.nixpkgs.follows = "nixpkgs";
    };

    codex-cli-nix = {
      url = "github:sadjow/codex-cli-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    janestreet-agent-skills = {
      url = "github:janestreet/agent_skills";
      flake = false;
    };

    catppuccin = {
      url = "github:catppuccin/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    katl = {
      url = "github:katl-dev/katl";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    proton-cachy = {
      url = "github:Zariel/proton-cachy.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-discord,
      home-manager,
      disko,
      llm-agents,
      codex-cli-nix,
      janestreet-agent-skills,
      catppuccin,
      katl,
      sops-nix,
      proton-cachy,
      ...
    }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
    in
    {
      nixosConfigurations = {
        gaming = nixpkgs.lib.nixosSystem {
          inherit system;
          specialArgs = { inherit proton-cachy; };
          modules = [
            ../roles/base
            sops-nix.nixosModules.sops
            ./default.nix
            disko.nixosModules.disko
            catppuccin.nixosModules.catppuccin
            home-manager.nixosModules.home-manager
            {
              home-manager = {
                useGlobalPkgs = true;
                useUserPackages = true;
                users.chris.imports = [
                  ../homes/chris
                  ./home
                  catppuccin.homeModules.catppuccin
                ];
                extraSpecialArgs = {
                  inherit
                    codex-cli-nix
                    llm-agents
                    janestreet-agent-skills
                    katl
                    nixpkgs-discord
                    ;
                };
              };
            }
          ];
        };
        # Boots the gaming PC to back it up and reinstall it; see gaming/REINSTALL.md.
        gaming-installer = nixpkgs.lib.nixosSystem {
          inherit system;
          modules = [ ./reinstall/installer.nix ];
        };
      };

      packages.${system} = {
        gamemode-waybar = pkgs.callPackage ../packages/gamemode-waybar/package.nix { };
        gaming-installer-iso = self.nixosConfigurations.gaming-installer.config.system.build.isoImage;
        gaming-reinstall-prepare = (import ./reinstall/scripts.nix { inherit pkgs; }).prepare {
          gaming = self.nixosConfigurations.gaming;
          sourceRev = self.rev or self.dirtyRev or "unknown";
        };
      };
    };
}
