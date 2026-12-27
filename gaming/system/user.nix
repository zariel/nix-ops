{ lib, pkgs, ... }:
{
  users = {
    groups = {
      apps.gid = 568;
      shared.gid = 3005;
      # The Steam library archive stores numeric group IDs and ACLs.
      steam.gid = 982;
    };
    users.chris = {
      isNormalUser = true;
      description = "chris";
      extraGroups = [
        "networkmanager"
        "wheel"
        "gamemode"
        "shared"
        "apps"
        "steam"
        "video"
        "render"
        "kvm"
        "libvirtd"
        "dialout"
      ];
      shell = pkgs.fish;
      packages =
        with pkgs;
        lib.mkBefore [
          kdePackages.ark
          kdePackages.dolphin
          kdePackages.dolphin-plugins
          kdePackages.gwenview
          kdePackages.kate
          kdePackages.kalk
          kdePackages.kio-extras
          kdePackages.okular
        ];
    };
  };

  programs = {
    fish.enable = true;

    _1password.enable = true;
    _1password-gui = {
      enable = true;
      package = pkgs._1password-gui.overrideAttrs (old: {
        postInstall = (old.postInstall or "") + ''
          # These bundled helpers also need Nix's loader and library paths.
          interpreter="$(patchelf --print-interpreter "$out/share/1password/1password")"
          rpath="$(patchelf --print-rpath "$out/share/1password/1password")"
          for helper in chrome_crashpad_handler 1Password-Crash-Handler 1password-mcp chrome-sandbox; do
            patchelf --set-interpreter "$interpreter" "$out/share/1password/$helper"
            patchelf --set-rpath "$rpath" "$out/share/1password/$helper"
          done
        '';
      });
      # Certain features, including CLI integration and system authentication support,
      # require enabling PolKit integration on some desktop environments (e.g. Plasma).
      polkitPolicyOwners = [ "chris" ];
    };
  };

  # Home Manager provides the session SSH agent.
  services.gnome.gcr-ssh-agent.enable = false;
}
