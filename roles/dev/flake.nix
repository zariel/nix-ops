# Pins what this role adds to a host. Hosts import the role as a module and read
# this lock through inputs.nix, so updating it here updates every host.
{
  inputs = {
    home-manager.url = "github:nix-community/home-manager";
    llm-agents.url = "github:numtide/llm-agents.nix";
    codex-cli-nix.url = "github:sadjow/codex-cli-nix";
    janestreet-agent-skills = {
      url = "github:janestreet/agent_skills";
      flake = false;
    };
    katl.url = "github:katl-dev/katl";
  };

  outputs = _: { };
}
