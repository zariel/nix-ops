# Readiness states that consumers order after. A restart, reload or stop of
# networkd, nftables or a readiness unit must never stop or restart another
# unit, so consumers only want and order after them.
{ config, lib, ... }:
let
  device = interface: "sys-subsystem-net-devices-${interface}.device";
  # Links whose configuration consumers wait for. lo has no device unit; the
  # others are re-awaited whenever their device reappears.
  linkInterfaces = [
    "bond0.10"
    "bond0.20"
    "bond0.30"
    "bond0.40"
    "bond0.60"
    "bond0.100"
    "bond0.3001"
    "wan0"
  ];
in
{
  systemd.targets.gateway-firewall = {
    description = "Gateway firewall policy loaded";
    bindsTo = [ "nftables.service" ];
    after = [ "nftables.service" ];
    upholds = [ "gateway-routing.target" ];
  };
  # Forwarding is static, set by sysctl at boot, so routing is ready once the
  # policy decides what is routed.
  systemd.targets.gateway-routing = {
    description = "Gateway firewall policy loaded and forwarding enabled";
    bindsTo = [ "gateway-firewall.target" ];
    after = [
      "gateway-firewall.target"
      "systemd-sysctl.service"
    ];
    wantedBy = [ "multi-user.target" ];
  };

  systemd.services = {
    # While nftables is active its policy-loaded state is restored after any stop or restart of it.
    nftables.upholds = [ "gateway-firewall.target" ];
    # Unlike upstream systemd-networkd-wait-online@, this is not bound to
    # networkd, so a networkd restart leaves it and its consumers running.
    "link-configured@" = {
      description = "networkd has configured %I";
      wants = [ "systemd-networkd.service" ];
      after = [ "systemd-networkd.service" ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-networkd-wait-online --timeout=0 -i %I";
      };
    };
    # switch-to-configuration reads X-RestartIfChanged from each instance's
    # own drop-ins, so each one restates it.
    "link-configured@lo" = {
      overrideStrategy = "asDropin";
      restartIfChanged = false;
    };
  }
  # Each device-bound instance starts when its device appears and stops when
  # it goes. Nothing reachable from multi-user.target may order after one
  # that waits on carrier or a lease, such as wan0.
  // lib.listToAttrs (
    map (
      interface:
      lib.nameValuePair "link-configured@${interface}" {
        overrideStrategy = "asDropin";
        restartIfChanged = false;
        bindsTo = [ (device interface) ];
        after = [ (device interface) ];
        wantedBy = [ (device interface) ];
      }
    ) linkInterfaces
  );
}
