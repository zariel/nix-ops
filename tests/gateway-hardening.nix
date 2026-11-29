{ pkgs, sopsModule }:
let
  system = import ./gateway-system.nix { inherit pkgs sopsModule; };
in
pkgs.testers.runNixOSTest {
  name = "gateway-hardening";
  globalTimeout = 360;
  nodes = system.nodes // {
    # The test reads the exact files the pre-switch check validates.
    gateway = { config, ... }: {
      imports = [ system.nodes.gateway ];
      environment.etc."gateway-preswitch-check".source = config.system.preSwitchChecksScript;
    };
  };
  testScript = builtins.readFile ./gateway-hardening.py;
}
