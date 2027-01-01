{ pkgs }:
let
  # Remove this patch and switch to Niri IPC when fullscreen events are available.
  # https://github.com/niri-wm/niri/discussions/1843
  wlrctl = pkgs.wlrctl.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./wlrctl-waituntilgone.patch ];
  });
  fullscreenWindow = pkgs.writeShellScript "niri-fullscreen-window" ''
    exec ${wlrctl}/bin/wlrctl toplevel "$1" state:active state:fullscreen
  '';
in
{
  active = "${fullscreenWindow} find";

  watch =
    {
      name,
      enter,
      leave,
    }:
    pkgs.writeShellScript name ''
      set -e
      while true; do
        if ${fullscreenWindow} find; then
          ${enter}
          ${fullscreenWindow} waituntilgone
        else
          ${leave}
          ${fullscreenWindow} waitfor
        fi
      done
    '';
}
