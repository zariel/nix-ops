# A host that Katl and the other repositories are developed on: the coding agents,
# and what VM tests and image builds need. It extends chris's home, so the host
# also needs roles/home.
#
# The importing flake passes its own inputs, so each host pins agent versions in
# its own lock file.
{
  llm-agents,
  codex-cli-nix,
  janestreet-agent-skills,
  katl,
  ...
}:
{ pkgs, ... }:
{
  imports = [
    ./agents
    ./libvirt.nix
  ];

  # mkosi builds run in a container.
  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
    defaultNetwork.settings.dns_enabled = true;
  };

  users.users.chris.extraGroups = [
    "kvm"
    "libvirtd"
  ];

  nixpkgs.overlays = [
    (_final: prev: {
      qemu_kvm = prev.qemu_kvm.overrideAttrs (old: {
        # https://lists.nongnu.org/archive/html/qemu-devel/2026-12/msg03171.html
        patches = old.patches ++ [ ./qemu-aio-posix-rearm-io-uring.patch ];
      });
    })
  ];

  environment.systemPackages = with pkgs; [
    go
    qemu_kvm
  ];

  home-manager = {
    users.chris.imports = [ ./home.nix ];
    extraSpecialArgs = {
      llmAgentPackages = llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
      inherit
        codex-cli-nix
        janestreet-agent-skills
        katl
        ;
    };
  };
}
