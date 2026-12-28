{ config, pkgs, ... }:

{
  # A SOPS restart would also start an inactive tunnel on profile changes.
  sops.secrets.airvpn = {
    sopsFile = ../../secrets/airvpn.yaml;
    key = "config";
  };

  networking.wg-quick.interfaces.airvpn = {
    autostart = false;
    configFile = config.sops.secrets.airvpn.path;
  };

  environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "vpn";
      text = ''
        case "$*" in
          start|stop) exec sudo systemctl "$1" wg-quick-airvpn.service ;;
          status) exec systemctl --no-pager status wg-quick-airvpn.service ;;
          *) echo "Usage: vpn {start|stop|status}" >&2; exit 2 ;;
        esac
      '';
    })
  ];
}
