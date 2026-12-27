{
  config,
  pkgs,
  llmAgentPackages,
  ...
}:
let
  home = config.home.homeDirectory;
  tools = import ./agents/tools.nix {
    inherit pkgs;
    inherit (llmAgentPackages) beads;
    claudeCode = config.programs.claude-code.package;
  };
in
{
  imports = [
    ./desktop/home.nix
    ./games/home.nix
    ./agents/home.nix
  ];

  home.sessionPath = [ "${home}/.local/bin" ];

  home.packages = with pkgs; [
    p7zip
    unzip
    wget
    unrar
    deploy-rs
    obsidian
    mpv
    bubblewrap
    rustup
    kubectl
    mkbrr
    tools.bd
    tools.claudeDev
    tools.formatCommitMessage
    gcc
    glow
    nodejs-slim # Runtime for the Codex plugin's Claude Code hooks and commands.
  ];

  home.shellAliases = {
    k = "kubectl";
  };

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;

    settings."*" = {
      IdentityAgent = "${home}/.1password/agent.sock";
    };
  };

  programs.gh = {
    enable = true;
    gitCredentialHelper.enable = true;
  };

  programs.nh.osFlake = "${home}/infra/nix-ops/gaming#nixosConfigurations.gaming";
}
