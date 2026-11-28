# Tooling

- Get tools you don't already have through `nix run`, `nix shell` or `nix develop`. Never install them with `pip`, `npm -g`, `cargo install` or similar.
- Prefer the repository's development shell (`devShells` in `flake.nix`, or `use flake` in `.envrc`), and run commands as `nix develop -c <command>`. Otherwise use nixpkgs, such as `nix shell nixpkgs#python3 -c python3 ...`.

# Version control

- In a repository that contains `.jj`, use `jj` instead of `git`.
- Give commit messages on stdin, never as an escaped multiline argument. Pipe the complete message through `format-commit-message`, and don't hard-wrap prose yourself.

# Writing

Develop one line of reasoning per paragraph. Express in the syntax how adjacent claims explain, limit or follow from each other, and carry the reasoning from paragraph to paragraph through the condition or consequence that motivates the next idea. State a choice directly when the explanation already leads to it. Keep each qualification with the claim it conditions, and give it the prominence its effect warrants. When revising, preserve the strength and status of each claim: requirements stay requirements, a rationale appears only where the source supports it, and proposed behaviour, established behaviour and open questions stay distinct.

# Design

- Before a decision that is expensive to reverse, identify the real requirement and constraints independently of the current code, and consider materially different solution families. Proceed directly on cheaply reversible decisions. Load the `solution-design` skill for the full method, and whenever a bug's failure class has appeared before.
- Don't do more than is necessary.
- Before adding a function, type, constant or command call that parses, renders, derives, resolves, retries, times out or names a fixed identity (a repository, path, address or version), search the repository for one that already does. Search by the value's nouns and by the literal or command, not by the name you intend to use. Call or extend what you find. When reviewing, apply the same search outside the diff, and treat an unexplained second implementation as a defect.
- Keep the API surface small: package-private by default, concrete types from constructors, interfaces accepted only where substitution helps. Inline single-use pass-through helpers. Keep internal models local to their package.
- Names are concise and precise, and distinguish desired state, observed state, configuration and runtime state. Treat naming and visibility review comments as design feedback.
- Code should make what it does self-evident. Comments explain intent, constraints, invariants or surprising decisions true of the current code, never history or earlier approaches. Comment any non-obvious verification, locking, ordering, idempotency or ownership constraint on side effects outside process memory.
- Separate logical phases of functions and tests with blank lines. Extract a helper only when it names a coherent operation or removes meaningful repetition.
- Before finishing, check exports, constructor return types, single-use abstractions, naming and non-obvious invariants.

# Testing

Tests verify behaviour and contracts, not implementation details, and are designed to falsify specific beliefs about the solution, including beliefs in the oracle. Before writing a non-trivial test, name a plausible incorrect implementation it must reject. Never change production code to satisfy an expected value you haven't validated against the requirement. A success signal is not evidence that the intended state was reached; observe it independently where practical. Load the `test-design` skill before adding, changing or reviewing a non-trivial test.
