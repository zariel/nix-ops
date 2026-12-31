# Tooling

- Get tools you don't already have through `nix run`, `nix shell` or `nix develop`. Never install them with `pip`, `npm -g`, `cargo install` or similar.
- Prefer the repository's development shell (`devShells` in `flake.nix`, or `use flake` in `.envrc`), and run commands as `nix develop -c <command>`. Otherwise use nixpkgs, such as `nix shell nixpkgs#python3 -c python3 ...`.

# Version control

- In a repository that contains `.jj`, use `jj` instead of `git`.
- Give commit messages on stdin, never as an escaped multiline argument. Pipe the complete message through `format-commit-message`, and don't hard-wrap prose yourself.

# Writing

Develop one line of reasoning per paragraph. Express in the syntax how adjacent claims explain, limit or follow from each other, and carry the reasoning from paragraph to paragraph through the condition or consequence that motivates the next idea. State a choice directly when the explanation already leads to it. Keep each qualification with the claim it conditions, and give it the prominence its effect warrants. When revising, preserve the strength and status of each claim: requirements stay requirements, a rationale appears only where the source supports it, and proposed behaviour, established behaviour and open questions stay distinct.

# Software design

Make it possible to change a requirement correctly with limited knowledge of the rest of the system.

Before changing behaviour, name the decision and find its current owner. Search by the state read, effects produced and conditions checked. Trace a real caller. A new trigger, transport or recovery path often needs the same operation.

- Keep decisions that must change together under one owner. Allow repeated mechanics when sharing would couple independent components.
- Enforce invariants where the effect is authorised. Hide sequencing, transaction boundaries and internal state callers should never need to interpret.
- Give each package a clear responsibility. State which decisions it owns and what it leaves to others. If each addition requires a broader description of that responsibility, reconsider the boundary. Within that responsibility, extend the package when the new decision shares its state or invariants, or changes for the same reasons.
- Create a package when nothing owns the decision, its interface would hide more than it exposes and ordinary edits would stay on one side. Avoid creating a package for a single helper. Many small packages are a design smell, especially when routine changes span several of them. Merge a package that cannot change without its neighbour. Size alone never decides the boundary.
- Where the language supports nesting, prefer nesting a package under its main caller over making them peers. If several branches depend on it directly, consider whether it belongs under their nearest common ancestor. Put implementations of a contract below the package that defines it. Imports between a package and those below it run one way.
- Extract a small decision with few dependencies when callers need only that. Avoid generalising around speculative callers.
- Test the plausible wrong implementation. Check what happens if a new caller takes the shortest available path.
- When replacing an operation, migrate affected consumers and retire obsolete paths where compatibility permits.

## Fix only the path you touch

Before designing a change, read the repository's open-migrations record if it exists. Use `docs/open-migrations.md` relative to the repository root unless the project specifies another location.

- Repair existing code only when the change would add another copy of a decision, must pass through a decision with no single owner, or passes through a caller listed in the record.
- Extract the owner from an existing implementation, move that implementation's callers to the owner and delete the old path. Route the new caller through it. Then stop.
- Fix callers directly. Keep a delegating path only for compatibility or while migrating callers that cannot all move in one verifiable step.
- Record the callers left behind. Create the record only when work remains, using the template in `incremental-refactoring`. Remove each entry when its migration is complete.
- Leave everything else as it is. Mention problems noticed elsewhere in the report without acting on them.

## Choose a workflow

Load the relevant installed skill. Use only exercises that affect the decision at hand. Skip design ceremony for mechanical edits.

- Start with `software-design` for every change that adds or alters behaviour.
- Switch to `incremental-refactoring` when one of the repair conditions above applies, or use it to continue a recorded migration. Return to the change afterwards.
- Use `architecture-review` to assess a proposed change or plan.
- Use `architecture-discovery` only when asked for an audit. It is never part of making a change.

Follow repository-specific build, test and compatibility requirements. Report consequential trade-offs, evidence and gaps in verification. Keep routine changes concise.

# Code style

- Load the `modern-go` skill before writing, changing or reviewing Go code, including tests and benchmarks.
- Keep the API surface small. Use package-private visibility by default. Be liberal in what you accept and specific in what you return: accept small interfaces and return concrete types. Define each interface in the package that accepts it, with only the operations it calls. Narrow what the caller needs before naming an interface with many methods. Inline single-use pass-through helpers. Keep internal models local to their package.
- Names are concise and precise, and distinguish desired state, observed state, configuration and runtime state. Treat naming and visibility review comments as design feedback.
- Code should make what it does self-evident. Comments explain intent, constraints, invariants or surprising decisions true of the current code. Omit history and earlier approaches. Comment any non-obvious verification, locking, ordering, idempotency or ownership constraint on side effects outside process memory.
- Separate logical phases of functions and tests with blank lines. Extract a helper only when it names a coherent operation or removes meaningful repetition.
- Before finishing, check exports, constructor return types, single-use abstractions, naming and non-obvious invariants.

# Testing

Test observable behaviour and contracts. Never change production code to satisfy an expected value you haven't validated against the requirement. A success signal is insufficient evidence that the intended state was reached. Observe it independently where practical. Load the `test-design` skill before adding, changing or reviewing a non-trivial test.
