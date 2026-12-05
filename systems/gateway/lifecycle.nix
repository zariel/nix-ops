# Link readiness that consumers order after. A restart, reload or stop of
# networkd or a readiness unit must never stop or restart another unit, so
# consumers only want and order after them.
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
  systemd.services = {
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
    # bless-boot runs only after boot-complete's first start job, so this waits,
    # rather than fails, while units retry. The routing state is the kernel-state
    # script keepalived's check starts from; BGP and carrier are not waited for.
    gateway-boot-ready = {
      description = "Gateway ready to count the boot as good";
      requiredBy = [ "boot-complete.target" ];
      before = [ "boot-complete.target" ];
      restartIfChanged = false;
      path = [ config.systemd.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = "infinity";
      };
      script = ''
        ready() {
          /etc/keepalived/gateway-routing-state || return 1
          # A keepalived that cannot run its check is not a good boot; the patterns are shared with gateway-vrrp-reclaim.
          ! journalctl -b -u keepalived --no-pager | grep -qFf /etc/keepalived/script-error-patterns || return 1
          for unit in systemd-networkd.service sshd.service keepalived.service frr.service kea-dhcp4-server.service link-configured@lo.service; do
            systemctl is-active --quiet "$unit" || return 1
          done
        }
        for _ in $(seq 300); do
          if ready; then
            exit 0
          fi
          sleep 2
        done
        echo "Gateway units not ready after 10 minutes" >&2
        exit 1
      '';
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
