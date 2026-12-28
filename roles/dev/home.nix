{
  config,
  pkgs,
  llmAgentPackages,
  ...
}:
let
  tools = import ./agents/tools.nix {
    inherit pkgs;
    inherit (llmAgentPackages) beads;
    claudeCode = config.programs.claude-code.package;
  };
in
{
  imports = [ ./agents/home.nix ];

  home = {
    sessionPath = [ "${config.home.homeDirectory}/.local/bin" ];

    packages = with pkgs; [
      bubblewrap
      deploy-rs
      gcc
      glow
      kubectl
      nodejs-slim # Runtime for the Codex plugin's Claude Code hooks and commands.
      rustup
      tools.bd
      tools.claudeDev
      tools.formatCommitMessage
      unzip
      wget
    ];

    shellAliases = {
      k = "kubectl";
    };
  };

  programs.gh = {
    enable = true;
    gitCredentialHelper.enable = true;
    settings.git_protocol = "ssh";
  };
}
