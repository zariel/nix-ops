{
  config,
  lib,
  pkgs,
  ...
}:
let
  toml = pkgs.formats.toml { };
in
{
  # remove this once https://github.com/nix-community/home-manager/issues/9397
  # and move back to it being managed by home-manager
  environment.etc."codex/config.toml".source = toml.generate "codex-config.toml" {
    sandbox_mode = "workspace-write";
    sandbox_workspace_write = {
      network_access = true;
      writable_roots = [
        config.home-manager.users.chris.xdg.cacheHome
      ];
    };
    model_reasoning_effort = "high";
    plan_mode_reasoning_effort = "xhigh";
    model_reasoning_summary = "detailed";
    personality = "pragmatic";
    approvals_reviewer = "auto_review";

    mcp_servers = (import ./mcp-servers.nix { inherit lib pkgs; }).codex;

    features = {
      multi_agent = true;
      apps = false;
      # Clients attach to the systemd service without installing a separate daemon package.
      daemon_auto_start = false;
      memories = true;
    };
    tui.whimsy = false;
  };
}
