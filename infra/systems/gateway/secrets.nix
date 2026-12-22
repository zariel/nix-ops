{ config, ... }:
{
  # The base role uses /etc/ssh/ssh_host_ed25519_key as the age identity.
  sops.useSystemdActivation = true;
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
    wants = [ "sops-install-secrets.service" ];
    after = [ "sops-install-secrets.service" ];
  };

  systemd.network.netdevs."20-wg01".wireguardConfig.PrivateKeyFile =
    config.sops.secrets.gateway-wireguard.path;

  # networkd starts early; do not let it read the netdev before its key exists.
  # A decryption failure must cost only WireGuard, never the links and the
  # out-of-band port, so the secrets are wanted rather than required.
  systemd.services.systemd-networkd = {
    wants = [ "sops-install-secrets.service" ];
    after = [ "sops-install-secrets.service" ];
  };
}
