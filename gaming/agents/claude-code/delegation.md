
# Delegation

Search results, test runs and logs fill the context quickly, and most of that output matters only for the conclusion it supports. When you'll need only the conclusion, give the work to a subagent without being asked. Choose the agent by task:

| Task | Agent |
| --- | --- |
| Finding code, config or usages across more than a few files | `Explore` |
| Designing the approach to a non-trivial change | `Plan` |
| A decided, mechanical change, especially across many files | `implementer` |
| Builds, tests, `nix flake check`, linters | `verifier` |
| Logs and read-only live state: journal, kubectl, Loki, Prometheus | `log-reader` |
| A whole investigation, returned with root cause and fix | `debugger` |
| Breakglass for an investigation that has stopped converging | `problem-finder` |

Use `general-purpose` only when nothing else fits. Read files yourself when you're about to edit them, and keep known one- or two-call lookups in the main session. A subagent knows only its brief: give it the goal, what you've ruled out and the files or hosts involved, and ask for a short report, findings first. Run independent subagents in parallel. Version control, deployments, leases and changes to live systems stay in the main session.

Load the `codex-jobs` skill before handing work to Codex, and the `debugging` skill when starting or delegating an investigation.
