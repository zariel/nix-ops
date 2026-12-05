{ lib, pkgs, ... }:
let
  apply = pkgs.writeShellScript "gateway-cake" ''
    set -eu
    tc=${pkgs.iproute2}/bin/tc
    # replace is idempotent and updates shaping without cycling the WAN link.
    $tc qdisc replace dev wan0 root cake bandwidth 950mbit dual-srchost nat rtt 20ms
    $tc qdisc replace dev ifb0 root cake bandwidth 900mbit dual-dsthost nat ingress rtt 20ms
    $tc qdisc replace dev wan0 handle ffff: ingress
    $tc filter replace dev wan0 parent ffff: protocol all pref 10 matchall action mirred egress redirect dev ifb0
  '';
  stop = pkgs.writeShellScript "gateway-cake-stop" ''
    # The redirect can outlive ifb0. Removing the ingress qdisc also removes
    # its filters, so ingress passes unshaped until the device comes back.
    ${lib.getExe' pkgs.iproute2 "tc"} qdisc del dev wan0 ingress 2>/dev/null || true
  '';
in
{
  # It applies when both devices exist and stops with either, so a replugged NIC
  # gets its shaping back.
  systemd.services.gateway-cake = {
    description = "WAN CAKE upload and download shaping";
    bindsTo = [
      "sys-subsystem-net-devices-wan0.device"
      "sys-subsystem-net-devices-ifb0.device"
    ];
    after = [
      "sys-subsystem-net-devices-wan0.device"
      "sys-subsystem-net-devices-ifb0.device"
    ];
    wantedBy = [
      "sys-subsystem-net-devices-wan0.device"
      "sys-subsystem-net-devices-ifb0.device"
    ];
    startLimitIntervalSec = 0;
    reloadIfChanged = true;
    serviceConfig = (import ./sandbox.nix) // {
      CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_NETLINK"
      ];
      MemoryMax = "128M";
      TasksMax = 32;
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
      ExecStart = apply;
      ExecReload = apply;
      ExecStopPost = stop;
    };
  };
}
