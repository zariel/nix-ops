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
  reverseZoneRouting =
    if cfg.dhcpReplicas.enable then
      replaceStrings [ "@DHCP_ZONES@" ] [ (generators.toLua { multiline = false; } dhcpDns.zones) ] (
        removeSuffix "\n" (builtins.readFile ./files/dnsdist/reverse-replicas.lua)
      )
    else
      removeSuffix "\n" (builtins.readFile ./files/dnsdist/reverse-static.lua);
  kubernetesDomains = generators.toLua { multiline = false; } cfg.kubernetesDomains;
  kubernetesHealthCheckDomain = builtins.toJSON "${builtins.head cfg.kubernetesDomains}.";
  dnsdistConfig =
    builtins.replaceStrings
      [
        "@KUBERNETES_DOMAINS@"
        "@KUBERNETES_HEALTH_CHECK_DOMAIN@"
        "@REVERSE_ZONE_ROUTING@"
      ]
      [
        kubernetesDomains
        kubernetesHealthCheckDomain
        reverseZoneRouting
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
      ];
      bindsTo = [ "sys-subsystem-net-devices-dnsvip.device" ];
      requires = [
        "bind.service"
        "blocky.service"
      ];
      wants = [
        "bind.service"
        "blocky.service"
      ];
      startLimitIntervalSec = mkForce 60;
      startLimitBurst = mkForce 5;
      serviceConfig = {
        ExecStartPre = dnsdistConfigCheck;
        Restart = "on-failure";
        RestartSec = "5s";
        TimeoutStartSec = "30s";
      };
    };
  };
}
