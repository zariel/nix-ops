{ config, ... }:
{
  # The base role uses /etc/ssh/ssh_host_ed25519_key as the age identity.
  sops.useSystemdActivation = true;
  # sysinit starts the installer. Let it recover at its own pace even
  # when several credential consumers are retrying at once.
  systemd.services.sops-install-secrets = {
    startLimitIntervalSec = 0;
    # A late key leaves networkd running with the netdev skipped. Ask it
    # to reread the file without waiting on a unit ordered after this one.
    postStart = ''
      if [ ! -e /sys/class/net/wg01 ] && systemctl is-active --quiet systemd-networkd.service; then
        systemctl --no-block reload systemd-networkd.service
      fi
    '';
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "5s";
      RestartSteps = 4;
      RestartMaxDelaySec = "1min";
    };
  };
  sops.secrets.gateway-wireguard = {
    sopsFile = ../../../secrets/gateway.yaml;
    key = "wireguard_private_key";
    owner = "root";
    group = "systemd-network";
    mode = "0440";
    reloadUnits = [ "systemd-networkd.service" ];
  };

  sops.secrets.gateway-cloudflare = {
    sopsFile = ../../../secrets/gateway-cloudflare.yaml;
    key = "cloudflare_api_token";
    owner = "root";
    mode = "0400";
    restartUnits = [ "ddclient.service" ];
  };
  sops.secrets.vpn-ddns = {
    sopsFile = ../../../secrets/vpn-ddns.yaml;
    key = "tsig_key";
    restartUnits = [ "ddclient.service" ];
  };
  # systemd copies the token in before the sandbox hides /run/secrets.
  systemd.services.ddclient = {
    serviceConfig.LoadCredential = [
      "cloudflare-api-token:${config.sops.secrets.gateway-cloudflare.path}"
      "vpn-ddns.key:${config.sops.secrets.vpn-ddns.path}"
    ];
    after = [ "sops-install-secrets.service" ];
  };

  systemd.network.netdevs."20-wg01".wireguardConfig.PrivateKeyFile =
    config.sops.secrets.gateway-wireguard.path;

  # Give the WireGuard key a chance to arrive before networkd reads the
  # netdev. Decryption failure must leave the other links usable.
  systemd.services.systemd-networkd.after = [ "sops-install-secrets.service" ];
}
