---
name: codex-jobs
description: Hand work to Codex: when to use it, how to call codex exec or katl-dev/katl's scripts/codex-role, model and effort choice, sandbox and context-window rules. Use before starting or briefing any Codex job.
---

## Codex

Codex runs on the operator's ChatGPT plan, so work handed to it spends no
Claude usage. Prefer it to `implementer` for a decided change and for a
self-contained investigation or second-opinion review whose result is a diff
or a short report. Codex has the same NetBox, Grafana, UniFi and Home
Assistant MCP servers, but changes through them stay in the main session.

Call `codex exec` directly from the main session rather than through the
`codex:codex-rescue` agent, which spends a Sonnet turn forwarding the prompt
and cannot request `max` effort. Stdout carries only Codex's final message:

```sh
codex exec -C <repo> -s workspace-write -m gpt-6.2-sol \
  -c model_reasoning_effort=medium "<brief>" 2>/dev/null
```

In katl-dev/katl, start Codex jobs only with
`scripts/codex-role <role> <task> @brief`. It runs each job as a
`katl-codex-<role>-<task>` systemd user unit, which outlives the agent that
started it, and the repository denies direct `codex exec`.

Use `-s read-only` for review and diagnosis, and `run_in_background` for
anything likely to run past a few minutes. Codex reads each repository's
`AGENTS.md`, so the brief covers the task, not the house rules. It edits only
the working copy; review its diff, then commit, deploy, lease and verify from
the main session as for any subagent.

| Model | Use for | Effort |
| --- | --- | --- |
| `gpt-6.2-sol` | Default: implementation, refactors, tests, Nix and config edits | `low` mechanical, `medium` usual, `high` multi-file or subtle |
| `gpt-6.2-astra` | Hard debugging, design-sensitive changes, adversarial review | `high`; `xhigh` or `max` when a cheaper pass failed |
| `gpt-6.1-terra` | Screenshots, images, UI and browser work; very large reads | `low` or `medium` |

Sol and Terra default to a 500k context window. When a run on either must hold
more, such as a large codebase read or a long log, add
`-c model_context_window=872000`, their current ceiling. Leave it off
otherwise: a long session resends its whole context each turn and compacts
later, which spends quota faster. Never override Astra's 272k window; give it
a narrow brief, and hand work that needs more context to Sol or Terra. Avoid `ultra`, which delegates to Codex's own subagents and
multiplies usage without the main session seeing the work.

The plugin's `/codex:review` and `/codex:adversarial-review` remain useful
when the operator asks for a Codex review of the current diff.

