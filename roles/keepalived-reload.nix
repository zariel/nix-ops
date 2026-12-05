{
  config,
  lib,
  options,
  ...
}:
let
  # Use the file rendered by nixpkgs, while giving the running daemon a
  # stable path it can reopen on SIGHUP.
  upstreamUnit =
    (lib.findFirst
      (
        definition:
        lib.hasSuffix "services/networking/keepalived/default.nix" (toString definition.file)
        && builtins.isAttrs definition.value
        && definition.value ? keepalived
      )
      (throw "nixpkgs keepalived module definition not found")
      options.systemd.services.definitionsWithLocations
    ).value.keepalived;
  execStart = upstreamUnit.serviceConfig.ExecStart;
  storePath = builtins.head (
    builtins.match ".* -f ([^ ]+) .*" (builtins.unsafeDiscardStringContext execStart)
  );
  configFile = "keepalived/keepalived.conf";
  renderedConfig = builtins.appendContext storePath (builtins.getContext execStart);
  inherit (config.systemd.services.keepalived) reloadIfChanged;
in
{
  environment.etc.${configFile}.source = renderedConfig;
  systemd.services.keepalived = {
    # The standby already reloads on any unit change. The primary reloads
    # only for configuration changes and restarts for other unit changes.
    restartTriggers = lib.optional reloadIfChanged renderedConfig;
    reloadTriggers = lib.optional (!reloadIfChanged) renderedConfig;
    serviceConfig.ExecStart = lib.mkForce (
      builtins.replaceStrings [ storePath ] [ "/etc/${configFile}" ] execStart
    );
  };
  system.preSwitchChecks.gateway-keepalived = ''
    ${config.services.keepalived.package}/bin/keepalived --config-test -f "$1/etc/${configFile}"
  '';
}
