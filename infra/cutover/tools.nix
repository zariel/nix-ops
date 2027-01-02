{ pkgs }:
pkgs.buildEnv {
  name = "gateway-cutover-tools";
  pathsToLink = [ "/bin" ];
  paths = with pkgs; [
    coreutils
    diffutils
    dig
    findutils
    gawk
    gnugrep
    gnused
    gnutar
    jq
    openssh
    python3
    ssh-to-age
    util-linux
    age
    libisoburn
  ];
}
