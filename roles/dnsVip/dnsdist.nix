{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  cfg = config.services.dnsVip;
  dhcpDns = import ../dhcp-dns/settings.nix { inherit lib; };
  resolverAddress = import ./resolver-address.nix;
  kubernetesDomains = generators.toLua { multiline = false; } cfg.kubernetesDomains;
  kubernetesHealthCheckDomain = builtins.toJSON "${builtins.head cfg.kubernetesDomains}.";
  dnsdistConfig =
    builtins.replaceStrings
      [
        "@KUBERNETES_DOMAINS@"
        "@KUBERNETES_HEALTH_CHECK_DOMAIN@"
        "@DHCP_ZONES@"
        "@RESOLVER_ADDRESS@"
      ]
      [
        kubernetesDomains
        kubernetesHealthCheckDomain
        (generators.toLua { multiline = false; } dhcpDns.zones)
        resolverAddress
      ]
      (builtins.readFile ./files/dnsdist/config.lua);
  dnsdistConfigPath = pkgs.writeText "dnsdist.conf" dnsdistConfig;
  dnsdistConfigCheck = pkgs.writeShellScript "dnsdist-configcheck" ''
    set -euo pipefail
    ${pkgs.lua}/bin/luac -p ${dnsdistConfigPath}
  '';
in
{
  config = mkIf cfg.enable {
    services.dnsdist = {
      listenAddress = builtins.head cfg.ipv4Addresses;
      listenPort = 53;
      extraConfig =
        concatMapStringsSep "\n" (
          address: "addLocal(${builtins.toJSON "${address}:53"}, {reusePort=true})"
        ) (builtins.tail cfg.ipv4Addresses)
        + "\n"
        + dnsdistConfig;
    };

    # Ensure dnsdist starts after the dnsvip interface is ready and after bind/blocky are running
    systemd.services.dnsdist = {
      after = [
        "sys-subsystem-net-devices-dnsvip.device"
        "bind.service"
        "blocky.service"
        "knot-resolver.service"
      ];
      bindsTo = [ "sys-subsystem-net-devices-dnsvip.device" ];
      requires = [
        "bind.service"
        "blocky.service"
      ];
      wants = [
        "bind.service"
        "blocky.service"
        "knot-resolver.service"
      ];
      startLimitIntervalSec = mkForce 60;
      startLimitBurst = mkForce 5;
      serviceConfig = {
        ProtectSystem = "strict";
        # Reset the packaged allowlist, which also permits AF_XDP.
        RestrictAddressFamilies = [
          ""
          "AF_UNIX AF_INET AF_INET6 AF_NETLINK"
        ];
        UMask = "0077";
        ExecStartPre = dnsdistConfigCheck;
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStartSec = "30s";
      };
    };
  };
}
