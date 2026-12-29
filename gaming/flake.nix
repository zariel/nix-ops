{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    catppuccin = {
      url = "github:catppuccin/nix";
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
            ../roles/dev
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
