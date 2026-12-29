---
name: test-design
description: Design, write or review tests. Use before adding or changing any non-trivial test, choosing a test boundary or oracle, fixing a failing test, or judging whether a test discriminates correct from incorrect behaviour.
---

# Testing

Tests should verify behavior and contracts rather than implementation details. Design tests to falsify specific beliefs about the solution, including beliefs embedded in the test oracle, rather than only confirming examples that agree with the implementation.

For non-trivial behavior, first consider whether the contract is sufficiently understood to encode directly in tests. For system-level, stateful or operator-facing changes, prefer exercising the complete workflow through the real public interface in a representative throwaway environment before reducing the observed behavior to automated tests. Verify resulting state through an independent observation path where practical rather than relying only on the component's own success signal.

* Test the narrowest stable boundary through which the behavior is meaningfully observable.
* A test should have one coherent reason to fail. It may cover multiple representative cases when they exercise the same behavior, invariant, boundary or regression.
* Before writing a non-trivial test, identify at least one plausible incorrect behavior or implementation that the test is intended to distinguish from the correct one. Choose inputs and observations for which those alternatives produce different results.
* Regression tests should reproduce the failure condition and assert the desired outcome. Where practical, confirm that the test would fail without the fix and for the intended reason.
* Treat every expected result as a claim about the contract, not as established truth. Before changing implementation code to satisfy a failing test, validate the oracle against the requirement, an authoritative specification, an independently derived example or observed external behavior. If the expected behavior is uncertain, resolve the requirement rather than encoding the assumption and changing production code to match it.
* Do not duplicate implementation formulas, branching logic or internal algorithms in expected values unless that exact algorithm is itself part of the contract.
* Avoid coupling tests to helper functions, internal state, mock call ordering or exact mechanisms unless those details are contractual.
* Exact values are appropriate only when the exact value is a requirement.
* For rendering and transformation code, prefer direct one-way tests with explicit expected output.
* Do not generate expected values by calling the helper under test or by reproducing the same algorithm through shared implementation helpers.
* Do not rely solely on round-trip tests when direct one-way expectations would expose symmetric defects more clearly.
* When validating externally visible effects, prefer an independent observation path where practical. For example, verify service state through the operating system, persisted configuration through the filesystem or network state through the kernel rather than asking the component under test to report whether its own operation succeeded.
* For stateful workflows, consider what happens after the immediate operation. Repeat the operation, exercise a dependent operation, restart or reload relevant components and verify persistence, convergence and idempotence where those properties are part of the contract.
* A successful return value, CLI exit status or API response is not sufficient evidence that the intended system state was reached unless that signal itself is the contract.

Before adding or accepting a test, ask:

* Could a substantially different but correct implementation still pass this test? If not, the test may be over-coupled.
* Could a plausible incorrect implementation also pass this test? If so, the test may not discriminate the behavior it claims to verify.
