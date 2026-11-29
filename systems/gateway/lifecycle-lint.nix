# Evaluation-time checks of the gateway's unit lifecycle model. Each rule reads
# the rendered unit text, so a setting made through any option form is seen.
# Only units that are provided by a module carry their own text; upstream units
# that NixOS merges as drop-ins expose only the drop-in here.
{ config, lib, ... }:
let
  units = config.systemd.units;
  services = config.systemd.services;
  unitText = name: (units.${name} or { text = ""; }).text;
  criticalUnits = map (name: "${name}.service") (import ./critical-units.nix) ++ [
    "nftables.service"
  ];

  # Every value of a `key=` line in a unit's rendered text, in order.
  assignments =
    key: unit:
    lib.concatMap (
      line:
      let
        match = builtins.match "${key}=(.*)" line;
      in
      lib.optional (match != null) (builtins.head match)
    ) (lib.splitString "\n" unit.text);

  # The space-separated words of every `key=` line.
  words = key: unit: lib.concatMap (lib.splitString " ") (assignments key unit);

  # systemd takes the last assignment of a key; null when the key is absent.
  effective = key: unit: lib.last ([ null ] ++ assignments key unit);

  offending = predicate: builtins.attrNames (lib.filterAttrs predicate units);

  providers = [
    "systemd-networkd.service"
    "sops-install-secrets.service"
    "nftables.service"
  ];
  strongKeys = [
    "Requires"
    "BindsTo"
    "PartOf"
    "Requisite"
  ];
  # boot-complete.target may order its Requisite= on nftables; nothing else may.
  allowedStrongEdge =
    name: key: dependency:
    name == "boot-complete.target" && key == "Requisite" && dependency == "nftables.service";
  strongEdges = offending (
    name: unit:
    lib.any (
      key:
      lib.any (dependency: builtins.elem dependency providers && !allowedStrongEdge name key dependency) (
        words key unit
      )
    ) strongKeys
  );

  upstreamWaits = offending (_: unit: lib.hasInfix "systemd-networkd-wait-online@" unit.text);

  stopCommands =
    service:
    lib.concatStringsSep "\n" (
      [
        (service.preStop or "")
        (service.postStop or "")
      ]
      ++ map toString (
        lib.toList (service.serviceConfig.ExecStop or [ ])
        ++ lib.toList (service.serviceConfig.ExecStopPost or [ ])
      )
    );
  teardowns = builtins.attrNames (
    lib.filterAttrs (
      _: service:
      lib.hasInfix "networkctl down" (stopCommands service)
      || lib.hasInfix "forwarding=0" (stopCommands service)
    ) services
  );

  keepalivedStartsFromStore = lib.any (line: lib.hasInfix " -f /nix/store/" line) (
    assignments "ExecStart" { text = unitText "keepalived.service"; }
  );

  restartPolicies = [
    "always"
    "on-failure"
    "on-abnormal"
    "on-abort"
    "on-watchdog"
  ];
  fragile = lib.filter (
    name:
    !builtins.hasAttr name units
    || !builtins.elem (effective "Restart" units.${name}) restartPolicies
    || effective "StartLimitIntervalSec" units.${name} != "0"
  ) criticalUnits;

  # The guard and the packet filter must be loaded before networkd raises a link.
  missingPreTarget =
    lib.filter
      (
        name:
        !builtins.hasAttr name units || !builtins.elem "network-pre.target" (words "Before" units.${name})
      )
      [
        "nftables.service"
        "gateway-guard.service"
      ];
in
{
  assertions = [
    {
      assertion = strongEdges == [ ];
      message = "Units must not Requires=, BindsTo=, PartOf= or Requisite= systemd-networkd, sops-install-secrets or nftables; use Wants= and After= instead: ${toString strongEdges}";
    }
    {
      assertion = upstreamWaits == [ ];
      message = "Units must not reference systemd-networkd-wait-online@, which is bound to networkd; use link-configured@ instead: ${toString upstreamWaits}";
    }
    {
      assertion = teardowns == [ ];
      message = "Stopping a unit must not bring links down or disable forwarding; remove the networkctl down or forwarding=0 step: ${toString teardowns}";
    }
    {
      assertion = !keepalivedStartsFromStore;
      message = "keepalived must read /etc/keepalived/keepalived.conf rather than a store path, so a reload sees the new configuration.";
    }
    {
      assertion = fragile == [ ];
      message = "Critical units must exist, restart with Restart=always, on-failure, on-abnormal, on-abort or on-watchdog, and set StartLimitIntervalSec=0 last: ${toString fragile}";
    }
    {
      assertion = missingPreTarget == [ ];
      message = "The packet filter must be Before=network-pre.target so it is loaded before any link is raised: ${toString missingPreTarget}";
    }
  ];
}
