---
name: incremental-refactoring
description: "Use during a change when it would add another copy of an existing decision, must pass through a decision with no single owner, or passes through a caller listed in the open-migrations record. Also use when asked to continue a recorded migration. Extracts one owner on the touched path, moves its callers to it directly, then stops and records what remains."
---
# Incremental refactoring

Repair existing structure only where the current change must pass through it. Work one decision at a time. Establish the intended contract before moving code.

The aim is modest on purpose. Each change leaves one decision with an owner, no new copies and no wrappers. Full consolidation happens over several changes, which keeps every diff reviewable and every step reversible.

## Check the trigger

Start only when one of these is true.

- The change would add another copy of a decision that already exists.
- The change must pass through a decision made in several places with no authoritative one.
- The change passes through a caller listed in the open-migrations record (docs/open-migrations.md unless AGENTS.md names another file).
- The user asks to continue a recorded migration.

Resemblance alone is not a trigger. Two sites that look alike may hold independent contracts. If none applies, return to the change.

## Steps

1. Check the repository's record for this decision if the file exists. If the entry names an established owner, use it and go to step 4.
2. Characterise the sites on the touched path. Separate intentional variation, confirmed bugs and unresolved product decisions. Keep behaviour corrections distinguishable from mechanical movement.
3. Extract a narrow owner from the existing implementation closest to the required contract. Change that implementation's callers to call the owner directly and delete the old entry point, so that neither a copy nor a wrapper is left. Verify those callers behave as before.
4. Route the new caller through the owner. Change the caller to supply what the owner needs instead of placing an adapter between them. Migrate any recorded caller the change passes through the same way.
5. Check that the least similar remaining caller could use the owner without a flag. Narrow the owner if it could not. Migrate that caller only when the fit cannot be shown any other way.
6. Stop. Record what remains, then return to the change.

Keep the move separate from the feature. Commit it first where you are committing. Otherwise finish and verify it before the feature builds on it, and report the two parts separately. A reviewer should be able to accept or revert either one alone.

## Fix callers, not wrappers

Change call sites to use the owner. A delegating entry point or an adapter is one more thing to maintain, hides which callers have really moved and tends to become permanent. Keep one only in these cases, and record it with its removal as the next step.

- A compatibility commitment requires the old entry point: a public interface, a persisted format or a mixed-version deployment.
- The old entry point has more callers than one verifiable step can change. Move the callers on the touched path and let the old entry point delegate for the rest. A temporary delegate is better than a second copy of the decision.

## Where to stop

- Leave callers the change does not pass through, however easy they look.
- Preserve ambiguous behaviour. When sites disagree and the requirement does not settle which is right, keep each site's current outcome and record the difference as undecided.
- Correct a confirmed bug in a remaining site only if the current change depends on it. Otherwise record it.
- If extraction cannot fit inside the change because of compatibility commitments, release coordination or dependency weight, reuse the closest existing implementation instead of writing another. Record the migration as not started and say so in the report.

## Record what remains

A partial migration spans sessions and the next session starts without this one's findings. Keep one entry per decision in the repository's open-migrations record. If work remains and the file does not exist, create it from the [template](open-migrations.md) bundled with this skill. Replace “None yet.” with the first entry.

### May a cancelled job run again?

- **Owner:** can_retry in jobs/eligibility
- **Migrated:** scheduled retry, manual retry
- **Remaining:** crash recovery in recovery/requeue writes job state directly
- **Known differences:** recovery ignores cancellation (undecided). Manual retry resets the retry budget (intentional).
- **Next step:** route recovery through can_retry and exercise restart after cancellation
- **Done when:** a search for writes to the job state field returns only the owner

The entry above is an example. Cite real paths and symbols. Record the search used so the next session can repeat it instead of trusting the list.

## Continue or finish a recorded migration

When asked to continue, take the entry's next step and nothing more unless the request covers more. Migrate remaining callers in independently verifiable steps. Move the caller with the most unusual constraints before assuming the rest will fit.

When the last caller moves, retire the old capability or route it through the owner if compatibility requires it. Repeat the recorded search and run regression tests. Simulate one likely rule change and confirm it needs one edit. Report any remaining bypass and how to remove it. Then remove the entry.

## Techniques

Use only the techniques the step in hand needs.

### Establish behaviour before moving code

Build a table of input or prior state, outcome per implementation, required outcome and evidence. Include failures, missing values and repeated calls. Use requirements and actual users to resolve disagreements. Preserve ambiguous behaviour until a change is justified.

For example, scheduled retry may reject exhausted work while an authorised manual retry can reset its budget. Both must reject a cancelled job. Test both the shared rule and the exception through public entry points. Use literal expected outcomes independent of production logic.

### Move consumers incrementally

Choose the smallest useful owner. Change callers to use it directly and delete the old entry point. Let an old entry point delegate only while a compatibility commitment or an unfinished migration requires it. Move a representative caller, then the caller with the most unusual constraints. Test after each step. Never double-execute live effects for comparison. Compare pure decisions using recorded inputs instead.

For mixed-version deployments, check what older readers or writers can still do. Preserve compatibility until the migration is complete. Recheck old symbols, direct state access and external effects before deleting obsolete code.

### Keep the old path from returning

Try removing or narrowing the bypass first. Prefer private representation, explicit transitions and package visibility. For a cross-process rule, enforce it at the service or storage boundary where feasible.

If legacy callers remain, allowlist specific existing exceptions and reject new ones with a narrow check. Test both an allowed and forbidden example. Remove exceptions as callers migrate. Avoid broad pattern bans that merely detect similar spelling.
