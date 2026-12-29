---
name: software-design
description: "Use when adding behaviour, changing a domain rule, designing an API or introducing a new caller, trigger or recovery path. Start here before writing code, even when the plan already names where the change goes. Not needed for mechanical edits."
---
# Software design

Start with one sentence describing the observable change. If the repository has an open-migrations record, read it for the decision involved. Trace the nearest existing operation from entry point to effect. Find the authoritative decision before committing to a design.

1. Identify what must agree across callers and what may legitimately vary. Search for a competing owner even when the plan names one.
2. For consequential boundaries compare two plausible designs, including extending the existing owner and giving the decision an owner of its own. Prefer the smallest change that removes an obligation from callers without coupling independent lifecycles.
3. Route the new consumer through the chosen owner. Adapt inputs at the edge. If reuse adds heavy dependencies, isolate the decision first. Revisit the plan if implementation reveals a better owner.
4. Exercise a case that distinguishes the intended design from the tempting shortcut. Run relevant repository checks and inspect the final diff for bypasses.

For a significant decision, summarise the owner, the permitted differences and the test that protects the rule. Avoid producing a separate report for routine work.

## When there is no single owner

Use the `incremental-refactoring` skill only for the decision the change must pass through. Switch to it when any of these holds, then return to step 3.

- The only way to add the behaviour is another copy of the decision.
- The decision is made in several places on the path the change takes and none is authoritative.
- The change passes through a caller listed in the open-migrations record.

Leave other existing code as it is. Mention problems noticed elsewhere in the report.

## Exercises

Use only the exercises that affect the decision at hand.

### Find the owner before adding behaviour

Describe the decision as a question a user could answer. For example, “May this machine accept a mutation while a trial boot is unresolved?”

Search for the state fields, error messages, storage writes and external commands involved. Trace at least one path backwards from the effect and forwards from a caller. Check sibling entry points and any design record explaining an exception.

Search earlier changes to a state field or error message with `jj log -r 'diff_lines(substring:"field")'` in a JJ repository or `git log -S` or `-G` in a Git repository. A later fix for a missed sibling path points to another site making the same decision. Co-change is a lead. Confirm the relationship in current code.

For each candidate record the input, decision, effect and callers. Decide whether it owns the rule, supplies facts or merely presents the result. If no owner is found, state what you searched. Place new authority where the necessary facts and enforcement capability meet.

### Test a boundary against a likely change

Pick one likely change from a recent bug or requirement. Trace it through both the proposed design and the existing one. List independent rule edits separately from test expectations, generated changes and mechanical caller updates.

Ask which omission would compile and silently produce the wrong result. Move that decision behind a boundary or arrange a test that detects the omission. Then try a change that should affect only one caller. If it now affects everyone, reconsider the coupling. Leave speculative features unimplemented.

### Inspect what a caller must know

Write the shortest correct call sequence from the public contract. Mark hidden preconditions, ordering, cleanup, failure classification, locking and atomicity. For each obligation ask whether a caller ever has a legitimate choice.

If every job completion must release a lease and append an event, let the completion operation own those steps. Keep notification formatting at the edge. Check whether the revised caller can be written from the public contract alone.

### Compare material design alternatives

Sketch the call site and dependency direction for two viable designs. Compare the same next change, most unusual real caller, failure case and migration cost in each. Consider removing an intermediate layer.

If combining the designs needs flags for every consumer, identify the smaller rule they share. If the rules can evolve independently, leave them apart. Record the reason and the concrete event that would warrant revisiting it.

### Try to bypass an invariant

Construct a plausible call that type-checks and violates the rule. Try direct writes, stale observations, zero values and duplicate delivery where relevant.

Prefer narrowing the available operation, requiring a validated value or checking the rule atomically at mutation time. A successful preflight cannot guarantee mutable state will remain unchanged. Test a bypass through an actual entry point and verify observable state after rejection.

### Reduce the cost of reuse

Trace exactly why reuse pulls in an unwanted dependency. Separate facts, decision, effect and presentation. Try passing a small value to a pure decision or putting a narrow interface at the consumer. Check the resulting dependency graph.

If two runtimes cannot share code economically, define common examples with expected outputs and exercise both implementations. Keep independently variable behaviour outside that contract. Avoid a shared utilities package with unrelated responsibilities.

### Compare execution and recovery paths

Trace normal execution, retry and restart from equivalent durable state. At each external effect or commit, ask what survives interruption, what a retry observes and whether repeating the effect is safe.

For a remote ban accepted before a local commit fails, simulate the next unrelated expiry as well as restart. Verify the desired ban survives both. Distinguish confirmed, pending and expired work. A local transaction alone cannot make a remote effect atomic.

Share transition rules where semantics agree. Keep distinct scheduling, cancellation and backoff where required. For irreversible effects establish how ambiguous outcomes are resolved before retrying.
