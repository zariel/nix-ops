{ config, lib, ... }:

let
  cfg = config.services.dnsVip;
  address = import ./unbound-address.nix;
in
{
  config = lib.mkIf cfg.enable {
    services.unbound = {
      enable = true;
      checkconf = true;
      resolveLocalQueries = false;
      enableRootTrustAnchor = true;
      settings.server = {
        interface = [ address ];
        access-control = [ "127.0.0.0/8 allow" ];
        module-config = ''"validator iterator"'';
        harden-dnssec-stripped = true;
        qname-minimisation = true;

        # Referrals must never turn into DNS queries to the LAN or our VIPs.
        do-not-query-localhost = true;
        do-not-query-address = [
          "0.0.0.0/8"
          "10.0.0.0/8"
          "100.64.0.0/10"
          "169.254.0.0/16"
          "172.16.0.0/12"
          "192.168.0.0/16"
          "224.0.0.0/4"
          "240.0.0.0/4"
          "::/128"
          "::ffff:0:0/96"
          "fc00::/7"
          "fe80::/10"
          "ff00::/8"
        ]
        ++ map (vip: "${vip}/32") cfg.ipv4Addresses;

        # Keep private namespaces local even if a public CNAME targets one.
        local-zone = [
          ''"cbannister.casa." static''
          ''"unifi." static''
        ];
      };
    };

    networking.nameservers = [ address ];
    services.resolved.settings.Resolve.FallbackDNS = [ ];
    systemd.services.unbound.serviceConfig.Slice = "dns-critical.slice";
  };
}
