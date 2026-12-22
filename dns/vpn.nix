{
  config,
  lib,
  pkgs,
  ...
}:
let
  nodes = (import ../roles/dhcp-dns/settings.nix { inherit lib; }).replicas;
  primary = builtins.head nodes;
  secondaries = lib.concatMapStrings (ip: "${ip}; ") (builtins.tail nodes);
  isPrimary = config.services.dnsVip.nodeIp == primary;
  zone = "vpn.cbannister.casa";
  file = "/var/lib/bind/${zone}";
  seed = pkgs.writeText "vpn-zone" ''
    $ORIGIN ${zone}.
    $TTL 300
    @ IN SOA dns1.cbannister.casa. hostmaster.cbannister.casa. ( 1 300 60 2592000 60 )
    @ IN NS dns1.cbannister.casa.
    @ IN NS dns2.cbannister.casa.
    @ IN NS dns3.cbannister.casa.
  '';
in
{
  sops.secrets.vpn-ddns = lib.mkIf isPrimary {
    sopsFile = ../secrets/vpn-ddns.yaml;
    key = "tsig_key";
    owner = "named";
    restartUnits = [ "bind.service" ];
  };

  services.dnsVip.monitoring.extraZones.${zone} = if isPrimary then "primary" else "secondary";

  # The TSIG include and journal exist only at runtime. The DNS role runs
  # named-checkconf before every start, after installing the seed and key.
  services.bind.checkConfig = !isPrimary;
  services.bind.extraConfig =
    if isPrimary then
      ''
        include "${config.sops.secrets.vpn-ddns.path}";
        zone "${zone}" {
          type primary;
          file "${file}";
          notify explicit;
          notify-source ${primary};
          also-notify { ${secondaries} };
          allow-transfer { ${secondaries} };
          update-policy { grant gateway-ddns name ${zone}. A; };
        };
      ''
    else
      ''
        zone "${zone}" {
          type secondary;
          file "${file}";
          primaries { ${primary}; };
          allow-transfer { none; };
        };
      '';

  systemd.services.bind.preStart = lib.mkIf isPrimary ''
    if [ ! -e ${file} ]; then
      ${pkgs.coreutils}/bin/install -m 0600 ${seed} ${file}
    fi
    ${pkgs.bind}/bin/named-checkzone -j ${zone} ${file}
  '';
}
