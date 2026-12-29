# Open migrations

Decisions that have an owner but still have callers outside it. Agents read this before designing a change and update it when a migration starts, advances or completes. Remove an entry when its last caller has moved and the old path is retired.

Keep one entry per decision. Cite paths or symbols. Keep entries short.

## Entry format

Title each entry with the decision as a question a user could answer, then give these fields.

- **Owner:** path and symbol, or "not started" with the closest existing implementation
- **Migrated:** callers already routed through the owner
- **Remaining:** each caller with its path and what makes it different, and any delegating entry point kept with the reason it is still needed
- **Known differences:** behaviour that differs between sites, each marked intentional, bug or undecided
- **Next step:** the smallest independently verifiable step
- **Done when:** the search that should return only the owner

## Entries

None yet.
