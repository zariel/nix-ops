{ osConfig, ... }:
{
  services.rex.enable = true;

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    # Agents push and pull unattended, so GitHub gets this host's own key. A
    # forwarded agent would ask for approval on the desktop, and goes away when
    # the login does.
    settings."github.com" = {
      User = "git";
      IdentityFile = osConfig.sops.secrets.develop-github-key.path;
      IdentitiesOnly = true;
    };
  };
}
