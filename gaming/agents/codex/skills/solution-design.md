---
name: solution-design
description: Choose a solution family before a decision that is expensive to reverse, and treat repeated failures as a design signal. Use when designing an architecture, interface, state model or ownership boundary, when complexity outgrows the chosen design, or when a bug's failure class has appeared before.
---

# Solution-space discipline

Optimize for choosing the right problem and ownership model before optimizing
an implementation.

For cheaply reversible implementation decisions, proceed directly.

Before making a decision that is expensive to reverse, first identify the
actual requirement and hard constraints, independently of the current code.

Then explore materially different solution families before selecting one.
In particular consider whether the requirement can be satisfied by:

- removing the mechanism entirely
- delegating responsibility to an existing primitive
- solving the problem at a different layer
- changing the interface so the problem disappears
- deriving state instead of storing or reconciling it
- using a standard mechanism instead of custom machinery

Do not generate alternatives merely for completeness. Explore when the
decision has meaningful cost of reversal or significant uncertainty.

For especially consequential architectural decisions, prefer independent
solution proposals before selecting an approach rather than asking one
proposal to critique itself.

After implementation begins, reopen the architectural decision when new
information materially changes an assumption or complexity grows beyond what
the chosen model predicted.

At that point, do not merely simplify the implementation. Ask whether the
chosen solution family is still correct.

## Repeated failures and responsibility

Repeated code suggests possible reuse. Repeated bugs suggest misplaced responsibility.

Treat repeated failure modes as a design signal. When a test exposes a bug,
identify the violated invariant or incorrect assumption in semantic terms,
rather than describing it only in terms of the affected feature. Before
considering the fix complete, search for other code that implements the same
responsibility, state transition, lifecycle, or assumption.

- If the same failure class has occurred in more than one implementation,
  perform a repository-wide audit and reassess the abstraction boundary before
  continuing with isolated fixes. Independent tests exposing the same failure
  class are stronger evidence for a missing abstraction than similar-looking code.
- If multiple implementations independently enforce the same retry, convergence,
  persistence, ownership, transaction, or error-handling semantics, consider
  moving those semantics behind a shared abstraction.
- Prefer abstractions that make the invariant difficult or impossible for callers
  to violate. Do not merely extract similar control flow into a generic helper
  while leaving the important policy distributed among callers.
- Use repeated failures to identify the abstraction. Do not abstract solely
  because code has similar syntax; similar implementations may legitimately
  have different contracts.
- When introducing the abstraction, add focused tests for its shared contract.
  Retain feature-level tests where they verify integration or reproduce an
  important regression through public behavior.

