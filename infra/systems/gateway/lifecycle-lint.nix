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
  # Upholds= restarts the unit whenever the provider restarts, so it couples the
  # same way as the strong dependencies.
  strongKeys = [
    "Requires"
    "BindsTo"
    "PartOf"
    "Requisite"
    "Upholds"
  ];
  strongEdges = offending (
    _: unit:
    lib.any (key: lib.any (dependency: builtins.elem dependency providers) (words key unit)) strongKeys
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
  # A command line that takes a link down, such as `ip link set wan0 down`.
  linkDownCommand = line: lib.hasInfix "ip link set" line && lib.hasInfix " down" line;
  teardowns = builtins.attrNames (
    lib.filterAttrs (
      _: service:
      lib.hasInfix "networkctl down" (stopCommands service)
      || lib.hasInfix "forwarding=0" (stopCommands service)
      || lib.hasInfix "ip_forward=0" (stopCommands service)
      || lib.any linkDownCommand (lib.splitString "\n" (stopCommands service))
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
  # Units that wait for sops-install-secrets, which fails while a secret is broken.
  sopsDependents = offending (
    _: unit: builtins.elem "sops-install-secrets.service" (words "Wants" unit ++ words "Requires" unit)
  );
  hitsStartLimit =
    name: !builtins.hasAttr name units || effective "StartLimitIntervalSec" units.${name} != "0";
  fragile = lib.filter (
    name: hitsStartLimit name || !builtins.elem (effective "Restart" units.${name}) restartPolicies
  ) criticalUnits;
  # A timer-driven unit has no restart policy to check, but a start limit would still leave it failed.
  limited = lib.filter hitsStartLimit sopsDependents;

  # The guard and the packet filter must be loaded before networkd raises a link.
  missingPreTarget =
    lib.filter
      (
        name:
        !builtins.hasAttr name units
        || !builtins.elem "network-pre.target" (words "Before" units.${name})
        || !builtins.elem "network-pre.target" (words "Wants" units.${name})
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
      message = "Units must not Requires=, BindsTo=, PartOf=, Requisite= or Upholds= systemd-networkd, sops-install-secrets or nftables; use Wants= and After= instead: ${toString strongEdges}";
    }
    {
      assertion = upstreamWaits == [ ];
      message = "Units must not reference systemd-networkd-wait-online@, which is bound to networkd; use link-configured@ instead: ${toString upstreamWaits}";
    }
    {
      assertion = teardowns == [ ];
      message = "Stopping a unit must not bring links down or disable forwarding; remove the networkctl down, ip link set ... down, forwarding=0 or ip_forward=0 step: ${toString teardowns}";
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
      assertion = limited == [ ];
      message = "Units that Wants= or Requires= sops-install-secrets must set StartLimitIntervalSec=0 last, so a broken secret never leaves them failed for good: ${toString limited}";
    }
    {
      assertion = missingPreTarget == [ ];
      message = "The guard and the packet filter must be Wants= and Before=network-pre.target so they are loaded before any link is raised: ${toString missingPreTarget}";
    }
  ];
}
