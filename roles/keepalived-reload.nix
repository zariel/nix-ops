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
in
{
  environment.etc.${configFile}.source = renderedConfig;
  systemd.services.keepalived = {
    reloadTriggers = [ renderedConfig ];
    serviceConfig.ExecStart = lib.mkForce (
      builtins.replaceStrings [ storePath ] [ "/etc/${configFile}" ] execStart
    );
  };
  system.preSwitchChecks.gateway-keepalived = ''
    ${config.services.keepalived.package}/bin/keepalived --config-test -f "$1/etc/${configFile}"
  '';
}
