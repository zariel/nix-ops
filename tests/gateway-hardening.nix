{ pkgs, sopsModule }:
pkgs.testers.runNixOSTest {
  name = "gateway-hardening";
  globalTimeout = 360;
  inherit (import ./gateway-system.nix { inherit pkgs sopsModule; }) nodes;
  testScript = builtins.readFile ./gateway-hardening.py;
}
