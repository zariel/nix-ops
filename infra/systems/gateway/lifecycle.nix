{
  config,
  lib,
  ...
}:
let
  device = interface: "sys-subsystem-net-devices-${interface}.device";
  kea = config.services.kea.dhcp4;
  dhcpInterfaces = lib.optionals (kea.enable && config.systemd.network.enable) (
    lib.unique (
      kea.settings.interfaces-config.interfaces
      ++ lib.concatMap (subnet: lib.optional (subnet ? interface) subnet.interface) kea.settings.subnet4
    )
  );
  vrrpInterfaces = lib.unique (
    lib.concatMap (instance: [ instance.interface ] ++ instance.trackInterfaces) (
      lib.attrValues config.services.keepalived.vrrpInstances
    )
  );
  systemctl = "${config.systemd.package}/bin/systemctl";

  # A target follows its links. A daemon only Wants and starts After the
  # target, so replacing a device never takes down an already running daemon.
  # Each returning link pulls the target back in after a device loss.
  configured =
    description: interfaces:
    let
      links = map (interface: "link-configured@${interface}.service") interfaces;
    in
    {
      inherit description;
      bindsTo = links;
      after = links;
      wantedBy = links;
    };
  bootUnits = map (name: "${name}.service") (import ./critical-units.nix) ++ [
    "gateway-addresses-ready.target"
    "gateway-dhcp-links-ready.target"
    "gateway-vrrp-links-ready.target"
  ];
in
{
  systemd.targets = {
    gateway-addresses-ready = configured "Gateway service addresses configured" [ "lo" ];
    gateway-dhcp-links-ready = lib.mkIf (dhcpInterfaces != [ ]) (
      configured "DHCPv4 interfaces configured" dhcpInterfaces
    );
    gateway-vrrp-links-ready = lib.mkIf (vrrpInterfaces != [ ]) (
      configured "VRRP interfaces and tracked links configured" vrrpInterfaces
    );
  };

  systemd.services = {
    kea-dhcp4-server = lib.mkIf (dhcpInterfaces != [ ]) {
      wants = [ "gateway-dhcp-links-ready.target" ];
      after = [ "gateway-dhcp-links-ready.target" ];
      # A new interface needs networkd to apply the generation before Kea
      # opens its sockets. Other settings can still reload in place.
      restartTriggers = lib.mkForce dhcpInterfaces;
    };
    # Unlike upstream systemd-networkd-wait-online@, this is not bound to
    # networkd, so a networkd restart leaves it and its consumers running.
    "link-configured@" = {
      description = "networkd has configured %I";
      after = [ "systemd-networkd.service" ];
      restartIfChanged = false;
      startLimitIntervalSec = 0;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = "on-failure";
        RestartSec = "2s";
        ExecStart = "${config.systemd.package}/lib/systemd/systemd-networkd-wait-online --timeout=0 -i %I";
      };
    };
    # switch-to-configuration reads X-RestartIfChanged from each instance's
    # own drop-ins, so each one restates it.
    "link-configured@lo" = {
      overrideStrategy = "asDropin";
      restartIfChanged = false;
    };
    # bless-boot runs only after boot-complete's first start job. Keep that
    # job pending while daemons retry, even if the first start failed.
    gateway-boot-ready = {
      description = "Gateway ready to count the boot as good";
      requiredBy = [ "boot-complete.target" ];
      before = [ "boot-complete.target" ];
      restartIfChanged = false;
      path = [ config.systemd.package ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = "10min";
      };
      script = ''
        ready() {
          for pending in ${lib.escapeShellArgs bootUnits}; do
            systemctl is-active --quiet "$pending" || return 1
          done
          pending="firewall policy and forwarding"
          /etc/keepalived/gateway-routing-state || return 1
          pending="keepalived script execution error in the boot journal"
          ! journalctl -b -u keepalived --no-pager | grep -qFf /etc/keepalived/script-error-patterns
        }
        previous=
        until ready; do
          if [ "$previous" != "$pending" ]; then
            echo "Boot blocked by $pending" >&2
            previous=$pending
          fi
          sleep 2
        done
      '';
    };
  }
  # gateway-wan owns both WAN triggers, including a NIC present in the
  # initrd. Its link check can wait for a lease without delaying local boot.
  // lib.listToAttrs (
    map (
      interface:
      lib.nameValuePair "link-configured@${interface}" {
        overrideStrategy = "asDropin";
        restartIfChanged = false;
        bindsTo = [ (device interface) ];
        after = [ (device interface) ] ++ lib.optional (interface == "wan0") "gateway-wan.service";
        wantedBy = if interface == "wan0" then [ "gateway-wan.service" ] else [ (device interface) ];
        # Kea's existing packet socket uses the old ifindex after recreation.
        # Queue a reload without waiting for a unit ordered after this one.
        serviceConfig.ExecStartPost = lib.mkIf (lib.elem interface dhcpInterfaces) "${systemctl} --no-block try-reload-or-restart kea-dhcp4-server.service";
      }
    ) (lib.unique (dhcpInterfaces ++ vrrpInterfaces ++ [ "wan0" ]))
  );
}
