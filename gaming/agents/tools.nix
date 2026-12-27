{
  pkgs,
  beads,
  claudeCode,
}:
{

  formatCommitMessage = pkgs.callPackage ./format-commit-message.nix { };

  bd = pkgs.writeShellApplication {
    name = "bd";

    runtimeInputs = [
      pkgs.systemd
    ];

    text = ''
      exec systemd-run \
        --user \
        --scope \
        --quiet \
        --collect \
        --property=MemoryHigh=2G \
        --property=MemoryMax=4G \
        --property=MemorySwapMax=1G \
        ${pkgs.lib.getExe' beads "bd"} "$@"
    '';
  };

  # katl-dev-run (from programs.katl-dev.runner) runs Claude in a delegated
  # katl-dev.slice scope with the cgroupfs Podman manager, so VM worlds and
  # containers are accounted to the development slice.
  claudeDev = pkgs.writeShellApplication {
    name = "claude-dev";

    text = ''
      exec katl-dev-run ${pkgs.lib.getExe claudeCode} "$@"
    '';
  };
}
