---
name: debugging
description: Run or delegate a debugging investigation: hypothesis ownership, briefing evidence-gathering subagents, when to hand off to debugger, and when to call problem-finder. Use when starting an investigation of a defect or failure, or when one is not converging.
---

## Debugging

Whoever debugs owns the hypotheses and the fix, and subagents gather
evidence for it. Brief them with a question that could falsify the current
hypothesis rather than one that invites confirmation, and ask them to list
anything else anomalous they saw, one line each. Read the decisive evidence
yourself, and keep tight reproduce-and-fix loops in your own context.

Debug in the main session when the problem is close to the work in hand.
Hand the whole investigation to `debugger` when it is broad or long enough
to crowd out that work, and say whether it should also fix the problem. Its
report separates observation from inference; check that its root cause
explains every symptom before acting on it. Any fix it makes is left in the
working copy, so commit, deploy and verify it on the live system from the
main session.

Call `problem-finder` when an investigation stops converging: two fixes that
did not resolve the symptom, three falsified hypotheses, contradictory
evidence, behavior believed impossible, or rechecking what has already been
checked. `debugger` follows the same rule. Brief it with the symptom, the raw
observations and what was tried, but not the current theory, then reassess
the model against its report. It runs at maximum effort, so use it only at
these points or when the operator asks for breakglass.
