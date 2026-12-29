---
name: architecture-review
description: "Use for read-only review of a diff or plan for competing owners, leaked obligations, unsafe bypasses and unnecessary coupling. Also checks that any refactoring inside the change stayed on the path the change needed."
---
# Architecture review

Read the issue, plan and diff. Trace changed behaviour outside the diff. Challenge ownership choices in the plan when evidence warrants it. Leave the working tree unchanged.

For each candidate, cite the new and existing sites. Identify the shared obligation, a concrete disagreement or likely next edit, user-visible consequences and the smallest correction. Evaluate the cost of joining the sites for the least similar caller.

- Flag present defects with a reproducible scenario and a regression test.
- Request correction when the change adds a competing authority for a required invariant and a practical owner exists. Explain what could silently drift.
- Distinguish pre-existing debt from newly introduced risk. Recommend an entry in the open-migrations record instead of widening the change.
- Leave independent contracts apart when justified. Avoid findings based on resemblance alone.

When the change includes an incremental refactoring, check five things. The move can be accepted or reverted apart from the feature. It stayed on the path the change passes through. No copy of the decision was added. Callers were changed to use the owner, and any wrapper or adapter left behind has a stated compatibility reason. The callers left behind are recorded with the search that found them.

Return findings in severity order. State what was checked and any material gaps. Do not publish reviews or create issues unless requested.

## Exercises

Use only the exercises that affect the finding at hand.

### Compare contracts across paths

Start at the added decision or effect. Search other names for the same operation. Compare inputs, permitted states, output, effects, error handling and repetition. Try an input on which both paths must agree.

A smoke test running a second bootstrap pipeline can pass while production fails. Trace the product operation actually reached. A separate test oracle computing an expected result independently can be valuable. Preserve that distinction.

### Find leaked caller obligations

Read each new call site. Look for field combinations, switch statements, required call sequences and error-message parsing. What must an author remember that the operation could enforce?

Show a plausible omission and its effect. If a precondition belongs at the write boundary, check all writes including privileged entry points. Verify that legitimate exceptions remain explicit and tested.

### Review the next likely edit

Name one requirement change and mark every site requiring independent judgement. Discount generated output, one-time migrations and predictable mechanical edits. Identify an omission tests or the compiler would miss.

Compare the cost of a common owner with the cost of keeping the paths aligned. Include dependencies, flags, release coordination and legitimate local variation. Propose the smallest correction that preserves the most unusual caller.
