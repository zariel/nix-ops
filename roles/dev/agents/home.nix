{
  pkgs,
  katl,
  codex-cli-nix,
  janestreet-agent-skills,
  llmAgentPackages,
  config,
  lib,
  osConfig,
  ...
}:
let
  home = config.home.homeDirectory;
  agentGhConfig = "${config.xdg.stateHome}/katl-dev/gh-agents";

  sharedContext = builtins.readFile ./codex/context.md;
  sharedSkills = {
    architecture-discovery = ./codex/skills/architecture-discovery;
    architecture-review = ./codex/skills/architecture-review;
    incremental-refactoring = ./codex/skills/incremental-refactoring;
    modern-go = ./codex/skills/modern-go;
    socratic-tutor = "${janestreet-agent-skills}/socratic-tutor";
    software-design = ./codex/skills/software-design;
    test-design = ./codex/skills/test-design.md;
  };
in
{
  imports = [ katl.homeManagerModules.katl-dev ];

  programs = {
    katl-dev = {
      enable = true;
      watcher = {
        enable = true;
        notify = false;
      };
      runner.enable = true;
    };

    claude-code = {
      enable = true;
      package = llmAgentPackages.claude-code;
      context = sharedContext + builtins.readFile ./claude-code/delegation.md;
      agentsDir = ./claude-code/agents;
      skills = sharedSkills // {
        codex-jobs = ./claude-code/skills/codex-jobs.md;
        debugging = ./claude-code/skills/debugging.md;
      };
      mcpServers = (import ./mcp-servers.nix { inherit lib pkgs; }).claude-code;
      # Merge into the existing settings so changes made through /config persist.
      mutableSettings = true;
      settings = {
        extraKnownMarketplaces.openai-codex.source = {
          source = "github";
          repo = "openai/codex-plugin-cc";
        };
        enabledPlugins."codex@openai-codex" = true;
        effortLevel = "high";
        permissions = {
          defaultMode = "auto";
          allow = [ "Bash(git worktree remove:*)" ];
          # --force discards uncommitted changes in the worktree.
          ask = [ "Bash(git worktree remove --force:*)" ];
        };
        spinnerTipsEnabled = false;
        attribution = {
          commit = "";
          pr = "";
          sessionUrl = false;
        };
      };
    };

    codex = {
      enable = true;
      package = codex-cli-nix.packages.${pkgs.stdenv.hostPlatform.system}.default;
      context = sharedContext;
      skills = sharedSkills // {
        draft-commit = ./codex/skills/draft-commit.md;
        technical-doc-writer = ./codex/skills/technical-doc-writer;
      };
    };
  };

  systemd.user.sockets.katl-queue-watch.Unit.ConditionPathExists = agentGhConfig;

  systemd.user.services = {
    # The watcher reads GitHub as the agents do, with the agents' fine-grained
    # token rather than the maintainer's own credential.
    katl-queue-watch = {
      Unit.ConditionPathExists = agentGhConfig;
      Service.Environment = [ "GH_CONFIG_DIR=${agentGhConfig}" ];
    };

    codex-app-server = {
      Unit = {
        Description = "Codex background server";
        X-Restart-Triggers = [ osConfig.environment.etc."codex/config.toml".source ];
      };

      Service = {
        ExecStart = "${pkgs.lib.getExe config.programs.codex.package} app-server --listen unix://";
        WorkingDirectory = home;
        Environment = [
          "PATH=/run/wrappers/bin:${config.home.profileDirectory}/bin:/run/current-system/sw/bin"
        ];
        Restart = "on-failure";
        RestartSec = 2;
        # Let the server shut down its workers before systemd kills remaining children.
        KillMode = "mixed";
        TimeoutStopSec = 75;
      };

      Install.WantedBy = [ "default.target" ];
    };
  };

  # Global service switching can stop UWSM, so restart only a changed Codex unit.
  home.activation.restartCodex = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    if ! ${pkgs.diffutils}/bin/cmp --quiet \
      "''${oldGenPath:-}/home-files/.config/systemd/user/codex-app-server.service" \
      "$newGenPath/home-files/.config/systemd/user/codex-app-server.service" 2>/dev/null \
      && env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
        ${pkgs.systemd}/bin/systemctl --user is-active --quiet codex-app-server.service
    then
      run env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
        ${pkgs.systemd}/bin/systemctl --user try-restart codex-app-server.service
    fi
  '';
}
