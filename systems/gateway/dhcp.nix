{
  config,
  lib,
  pkgs,
  ...
}:
let
  reservations = import ./reservations.nix;
  addresses = (import ../../roles/gateway-services/settings.nix).addresses;
  network = import ../../lib/network.nix;
  dns = import ../../roles/dhcp-dns/settings.nix { inherit lib; };
  subnets = dns.networks;
  interfaces = lib.mapAttrsToList (_: subnet: "bond0.${toString subnet.id}") subnets;
  networkReady = map (interface: "link-configured@${interface}.service") interfaces;
  # kea-dhcp4 loads its hooks from these paths, so the check reads them from the unit.
  keaEnvironment = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: value: "export ${name}=${lib.escapeShellArg value}"
    ) config.systemd.services.kea-dhcp4-server.environment
  );
  keaConfigTest = "${config.services.kea.package}/bin/kea-dhcp4 -t";
in
{
  imports = [
    ../../roles/dhcp-dns/primary.nix
    ./service-addresses.nix
  ];

  services.kea.dhcp4 = {
    enable = true;
    settings = {
      authoritative = true;
      # As VyOS's ping-check does, probe an address before offering it, so a
      # client still holding a lease Kea has no record of keeps its address.
      hooks-libraries = [
        {
          library = "${config.services.kea.package}/lib/kea/hooks/libdhcp_ping_check.so";
          parameters = {
            enable-ping-check = true;
            min-ping-requests = 1;
            reply-timeout = 100;
            ping-cltt-secs = 60;
          };
        }
      ];
      valid-lifetime = 28800;
      dhcp-ddns.enable-updates = true;
      ddns-override-no-update = true;
      ddns-override-client-update = true;
      ddns-replace-client-name = "when-not-present";
      ddns-generated-prefix = "host";
      # Renewals repair missed updates after an interruption or initial migration.
      ddns-update-on-renew = true;
      interfaces-config = {
        inherit interfaces;
        # Kea otherwise never retries an interface that was not usable when it
        # opened its sockets, such as a LAN link that has no carrier yet.
        service-sockets-max-retries = 1000000;
        service-sockets-retry-wait-time = 5000;
        service-sockets-require-all = false;
      };
      lease-database = {
        type = "memfile";
        persist = true;
        name = "/var/lib/kea/dhcp4.leases";
      };
      host-reservation-identifiers = [ "hw-address" ];
      # Reservations and leases are keyed by MAC within each subnet, including
      # devices that send different client IDs when booting another OS.
      match-client-id = false;
      option-data = [
        {
          name = "domain-name-servers";
          data = network.dnsVip;
        }
      ];
      option-def = [
        {
          name = "unifi-controller";
          code = 1;
          space = "vendor-encapsulated-options-space";
          type = "ipv4-address";
        }
      ];
      client-classes = [
        {
          name = "servers";
          test = "pkt.iface == 'bond0.10'";
        }
        {
          name = "ipxe";
          test = "member('servers') and (option[77].hex == 'iPXE' or option[77].hex == 0x0469505845)";
          boot-file-name = "http://${addresses.matchbox}/boot.ipxe";
        }
        {
          name = "efi";
          # Option 93 is an ordered list of 16-bit architecture identifiers.
          test = "match('^(....)*(0007|0009).*$', hexstring(option[93].hex, ''))";
        }
        {
          name = "pxe-efi";
          test = "member('servers') and not member('ipxe') and member('efi')";
          next-server = addresses.tftp;
          boot-file-name = "ipxe.efi";
        }
        {
          name = "pxe-bios";
          test = "member('servers') and not member('ipxe') and not member('efi')";
          next-server = addresses.tftp;
          boot-file-name = "undionly.kpxe";
        }
        {
          name = "unifi";
          test = "pkt.iface == 'bond0.100' and match('.*ubnt.*', option[60].hex)";
          option-data = [
            {
              name = "vendor-encapsulated-options";
              always-send = true;
            }
            {
              name = "unifi-controller";
              space = "vendor-encapsulated-options-space";
              data = "10.1.0.23";
              always-send = true;
            }
          ];
        }
      ];
      subnet4 = lib.mapAttrsToList (zone: subnet: {
        inherit (subnet) id;
        interface = "bond0.${toString subnet.id}";
        subnet = "${subnet.prefix}.0/24";
        pools = [
          { pool = "${subnet.prefix}.200 - ${subnet.prefix}.${if zone == "roon" then "239" else "254"}"; }
        ];
        valid-lifetime = if zone == "guest" then 3600 else 28800;
        ddns-qualifying-suffix = "${zone}.${dns.domain}";
        reservations = lib.mapAttrsToList (name: values: {
          hostname = name;
          hw-address = builtins.elemAt values 0;
          ip-address = builtins.elemAt values 1;
        }) reservations.${zone};
        option-data = [
          {
            name = "routers";
            data = "${subnet.prefix}.1";
          }
        ]
        ++
          lib.optional
            (builtins.elem zone [
              "servers"
              "trusted"
              "roon"
              "lan"
            ])
            {
              name = "ntp-servers";
              data = addresses.ntp;
            }
        ++
          lib.optional
            (builtins.elem zone [
              "servers"
              "trusted"
              "iot"
              "roon"
            ])
            {
              name = "domain-name";
              data = "cbannister.casa";
            };
      }) subnets;
    };
  };

  # Kea waits only for the LAN links, so WAN and unplugged spare ports do not
  # gate DHCP. link-configured@ is not bound to networkd, so Kea uses wants and
  # after, and a networkd restart leaves it running.
  #
  # The configuration path is stable, so a config-only change reloads Kea, which
  # rereads it on SIGHUP, rather than restarting it. Restarts back off and never
  # hit a start limit.
  systemd.services.kea-dhcp4-server = lib.mkMerge [
    (lib.mkIf config.systemd.network.enable {
      wants = networkReady;
      after = networkReady;
    })
    {
      startLimitIntervalSec = 0;
      restartTriggers = lib.mkForce [ ];
      reloadTriggers = [ config.environment.etc."kea/dhcp4-server.conf".source ];
      # The reload tests the configuration before SIGHUP, because systemd stops at the
      # first failing ExecReload command, so an invalid configuration keeps the
      # running daemon's configuration. The unit's environment supplies the hook paths.
      serviceConfig = {
        ExecReload = lib.mkForce [
          "${keaConfigTest} /etc/kea/dhcp4-server.conf"
          "${lib.getExe' pkgs.coreutils "kill"} -HUP $MAINPID"
        ];
        RestartSec = "1s";
        RestartSteps = 5;
        RestartMaxDelaySec = "30s";
      };
    }
  ];

  # The build cannot run Kea against its hooks the way the gateway does, so this
  # checks the new configuration with the new Kea before anything is activated.
  system.preSwitchChecks.gateway-kea = ''
    ${keaEnvironment}
    ${keaConfigTest} "$1/etc/kea/dhcp4-server.conf" || {
      echo "gateway kea configuration check failed" >&2
      exit 1
    }
  '';

  # Replies must preserve the request's destination address for the TFTP
  # conntrack helper on this router with multiple local addresses.
  services.atftpd = {
    enable = true;
    root = "/var/lib/tftpboot";
    # Use IPv4 packet metadata rather than IPv4-mapped IPv6 addresses.
    extraOptions = [ "--bind-address ${addresses.tftp}" ];
  };
  systemd.services.atftpd = {
    wants = [ "link-configured@lo.service" ];
    after = [ "link-configured@lo.service" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
  systemd.tmpfiles.rules = [ "d /var/lib/tftpboot 0755 root root -" ];
}
