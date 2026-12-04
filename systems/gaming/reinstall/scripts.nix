{ pkgs }:
let
  inherit (pkgs) lib;
  common = builtins.readFile ./common.sh;
  tools = with pkgs; [
    coreutils
    findutils
    gnutar
    util-linux
    nfs-utils
  ];
in
{
  # Runs on the old system: publishes the Btrfs system to the NAS cache.
  prepare =
    { gaming, sourceRev }:
    pkgs.writeShellApplication {
      name = "gaming-reinstall-prepare";
      runtimeInputs = tools ++ [ pkgs.nix ];
      text = ''
        ${common}
        toplevel=${gaming.config.system.build.toplevel}
        disko_script=${gaming.config.system.build.diskoScript}
        source_rev=${lib.escapeShellArg sourceRev}
        ${builtins.readFile ./prepare.sh}
      '';
    };

  # Runs from the installer image: backs up the old system and installs the new one.
  gaming-reinstall = pkgs.writeShellApplication {
    name = "gaming-reinstall";
    runtimeInputs = tools ++ [
      pkgs.diffutils
      pkgs.e2fsprogs
      pkgs.gawk
      pkgs.openssh
    ];
    text = common + builtins.readFile ./gaming-reinstall.sh;
  };
}
