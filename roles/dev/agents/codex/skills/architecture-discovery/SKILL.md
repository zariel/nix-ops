---
name: architecture-discovery
description: "Use only when asked for a read-only audit of a subsystem or repository, to locate distributed decisions, competing state transitions and high-value refactoring opportunities. Not part of making a change."
---
# Architecture discovery

This is a planned audit. During a change, use software-design to find the one owner the change needs.

Bound the investigation by domain, revision and available history. Leave files unchanged. Start with a responsibility map before ranking findings.

1. Enumerate entry points and effects. Search backwards from writes as well as forwards from consumers.
2. Group by behavioural question. Check code, tests and history for actual disagreement. Track searched areas and unexamined paths.
3. Prioritise by consequence of disagreement, likelihood of change, ease of bypass and cost of migration.
4. For each high-value candidate propose a narrow first step with an observable acceptance test. Preserve independently variable behaviour.

Return a compact map, ranked findings with source locations and coverage gaps. Distinguish observed defects from latent risks. Do not infer completeness from search results.

Phrase each high-value candidate so it can be copied into the open-migrations record (docs/open-migrations.md unless AGENTS.md names another file). Write to the record only when asked.

## Exercises

Use only the exercises the audit needs.

### Build a responsibility map

Use one row per decision and cite paths or symbols. Split superficially similar operations when their contracts differ.

| Decision | Authority | Consumers and bypasses | Evidence | Next check |
|---|---|---|---|---|
| Can cancelled work run again? | Scheduler eligibility check | Manual retry writes directly | Both write sites found | Exercise manual retry after cancellation |

Replace the example with repository evidence. Include uncertainty about ownership. Verify high-risk candidates by tracing the same prior state through each path, including the external effect. End with areas searched and meaningful omissions.

### Trace authority through dependencies

List who can write the state, issue the command or construct an authoritative value. Follow adapters, callbacks, registered handlers and external scripts. Distinguish readers from interpreters and writers.

Check where moving the rule would introduce cycles, a heavier runtime or coordination across releases. Try the narrowest package that can represent the facts. Name any paths obscured by dynamic dispatch or missing source.

### Use history to find hidden obligations

Start with recent fixes touching the target. In a JJ repository, use `jj log --summary <path>` to select changes, then `jj show <revision>` to inspect each whole change. Search earlier changes to the rule with `jj log -r 'diff_lines(substring:"field")'`. In a Git repository, use `git log --name-status -- <path>`, `git show <commit>` and `git log -S` or `-G`.

Look for the same judgement repeated across files or a later fix for a missed sibling path. Exclude generated changes, formatting and bulk renames. Co-change is a lead. Confirm the relationship in current code. If history is unavailable, report that limitation.
