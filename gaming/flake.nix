{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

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
    inputs@{
      self,
      nixpkgs,
      disko,
      catppuccin,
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
            (import ../roles/home inputs)
            (import ../roles/dev inputs)
            sops-nix.nixosModules.sops
            ./default.nix
            disko.nixosModules.disko
            catppuccin.nixosModules.catppuccin
            {
              home-manager.users.chris.imports = [
                ./home.nix
                catppuccin.homeModules.catppuccin
              ];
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
