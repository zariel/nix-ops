# Chris's home, for the hosts he works on interactively. Servers leave it out.
#
# The importing flake passes its own inputs, so each host pins home-manager in
# its own lock file.
{ home-manager, ... }:
{ pkgs, ... }:
{
  imports = [ home-manager.nixosModules.home-manager ];

  users.users.chris.shell = pkgs.fish;

  home-manager = {
    useGlobalPkgs = true;
    useUserPackages = true;
    backupFileExtension = "backup";
    users.chris.imports = [ ../../homes/chris ];
  };
}
