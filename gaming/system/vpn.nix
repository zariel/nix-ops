{
  config,
  lib,
  pkgs,
  ...
}:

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
        profiles=(${lib.escapeShellArgs (builtins.attrNames config.networking.wg-quick.interfaces)})

        if [[ $* == list ]]; then
          for profile in "''${profiles[@]}"; do
            state=$(systemctl is-active "wg-quick-$profile.service") || true
            printf '%s %s\n' "$profile" "''${state:-unknown}"
          done
          exit 0
        fi

        for profile in "''${profiles[@]}"; do
          [[ $# -le 2 && $profile == "''${2-airvpn}" ]] || continue
          unit="wg-quick-$profile.service"
          case "''${1-}" in
            start|stop) exec sudo systemctl "$1" "$unit" ;;
            status) exec systemctl --no-pager status "$unit" ;;
          esac
        done

        echo "Usage: vpn list | vpn {start|stop|status} [profile]" >&2
        exit 2
      '';
    })
  ];
}
