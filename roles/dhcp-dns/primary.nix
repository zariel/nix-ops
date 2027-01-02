{
  config,
  lib,
  pkgs,
  ...
}:
let
  dns = import ./settings.nix { inherit lib; };
  directory = "/var/lib/bind";
  credential = "ddns-secret:${config.sops.secrets.gateway-ddns.path}";
  # Replicas ignore a zone whose serial is behind their copy. A primary that starts
  # from a new disk must therefore seed serials ahead of the previous primary's,
  # which are Unix times, as are the serials BIND assigns on each update.
  seed =
    serial: zone:
    pkgs.writeText "${zone}.zone" ''
      $ORIGIN ${zone}.
      $TTL 300
      @ IN SOA primary.${dns.domain}. hostmaster.cbannister.casa. (
        ${serial} 300 60 2592000 60
      )
      @ IN NS dns1.cbannister.casa.
      @ IN NS dns2.cbannister.casa.
      @ IN NS dns3.cbannister.casa.
      ${lib.optionalString (zone == dns.domain) "primary IN A ${dns.primary}"}
    '';
  seeds = lib.genAttrs dns.zones (seed "@serial@");
  checkSeeds = lib.genAttrs dns.zones (seed "1");
  checkKey = pkgs.writeText "kea-ddns-check.key" ''
    key "kea-ddns" {
      algorithm hmac-sha256;
      secret "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
    };
  '';
in
{
  sops.useSystemdActivation = true;
  sops.secrets.gateway-ddns = {
    sopsFile = ../../secrets/gateway-ddns.yaml;
    key = "tsig_secret";
    mode = "0400";
    restartUnits = [
      "bind.service"
      "kea-dhcp-ddns-server.service"
    ];
  };
  networking.resolvconf.useLocalResolver = false;
  services.bind = {
    enable = true;
    inherit directory;
    listenOn = [
      "127.0.0.1"
      dns.primary
    ];
    listenOnIpv6 = [ ];
    ipv4Only = true;
    forwarders = [ ];
    extraOptions = ''
      recursion no;
      notify-source ${dns.primary};
    '';
    extraConfig = ''include "/run/named/kea-ddns.key";'';
    zones = lib.genAttrs dns.zones (zone: {
      master = true;
      file = "${directory}/${zone}";
      slaves = dns.replicas;
      allowQuery = [ "127.0.0.1" ] ++ dns.replicas;
      extraConfig = ''
        notify explicit;
        serial-update-method unixtime;
        also-notify { ${lib.concatMapStrings (ip: "${ip}; ") dns.replicas} };
        // D2 maintains ownership records in both forward and reverse zones.
        update-policy { grant kea-ddns zonesub ${if zone == dns.domain then "A DHCID" else "PTR DHCID"}; };
      '';
    });
    # Check the generated configuration against seed data and a public test key.
    preCheckConfig = ''
      substituteInPlace "$target" --replace-fail /run/named/kea-ddns.key ${checkKey}
      ${lib.concatMapStringsSep "\n" (zone: ''
        substituteInPlace "$target" --replace-fail '${directory}/${zone}' '${checkSeeds.${zone}}'
      '') dns.zones}
    '';
  };

  # BIND and D2 retry with backoff until systemd can load the TSIG credential.
  systemd.services.bind = {
    wants = [ "gateway-addresses-ready.target" ];
    after = [
      "sops-install-secrets.service"
      "gateway-addresses-ready.target"
    ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      LoadCredential = [ credential ];
      UMask = "0077";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
    preStart = lib.mkAfter ''
      secret=$(cat "$CREDENTIALS_DIRECTORY/ddns-secret")
      printf 'key "kea-ddns" { algorithm hmac-sha256; secret "%s"; };\n' "$secret" > /run/named/kea-ddns.key
      ${lib.concatMapStringsSep "\n" (zone: ''
        # Seed once: overwriting a live zone would discard leases and its journal.
        if [ ! -e '${directory}/${zone}' ]; then
          sed "s/@serial@/$(date +%s)/" '${seeds.${zone}}' > '${directory}/${zone}.seed'
          mv '${directory}/${zone}.seed' '${directory}/${zone}'
        fi
      '') dns.zones}
      ${pkgs.bind}/bin/named-checkconf ${config.services.bind.configFile}
    '';
  };

  services.kea.dhcp-ddns = {
    enable = true;
    settings = {
      ip-address = "127.0.0.1";
      port = 53001;
      tsig-keys = [
        {
          name = "kea-ddns";
          algorithm = "HMAC-SHA256";
          secret-file = "/run/credentials/kea-dhcp-ddns-server.service/ddns-secret";
        }
      ];
      forward-ddns.ddns-domains = [
        {
          name = "${dns.domain}.";
          key-name = "kea-ddns";
          dns-servers = [ { ip-address = "127.0.0.1"; } ];
        }
      ];
      reverse-ddns.ddns-domains = map (zone: {
        name = "${zone}.";
        key-name = "kea-ddns";
        dns-servers = [ { ip-address = "127.0.0.1"; } ];
      }) dns.reverseZones;
    };
  };
  # BIND and D2 start independently. Restarting D2 leaves a stopped BIND alone.
  systemd.services.kea-dhcp-ddns-server = {
    wants = [ "gateway-addresses-ready.target" ];
    after = [
      "sops-install-secrets.service"
      "gateway-addresses-ready.target"
      "bind.service"
    ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      LoadCredential = [ credential ];
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
  # DNS availability must not determine whether clients can obtain a lease.
  systemd.services.kea-dhcp4-server.after = [ "kea-dhcp-ddns-server.service" ];
}
