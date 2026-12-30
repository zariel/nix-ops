---
name: modern-go
description: Use when writing, formatting, modifying or reviewing Go code, including tests and benchmarks. Choose current Go idioms and standard library APIs within the project's supported Go versions.
---

# Modern Go

Before writing a familiar workaround, check whether Go already provides the operation. Apply this to the code in scope. In review, distinguish a correctness issue from an optional simplification.

## Formatting Go changes

Format the Go files you change with `gofumpt -extra -w <files>`. Prefer the repository's formatter command when it includes this step. Follow its configured import groups and layout rules. Where the tooling leaves a choice, apply these defaults.

- Separate standard library, third-party and current-module imports with blank lines, in that order. Sort each group by import path. Identify local packages from the owning module path. Keep cgo preambles attached to `import "C"`.
- When an opening delimiter ends a line, start its matching closing delimiter on a new line aligned with the enclosing statement or field. Apply this at each nesting level. Keep required trailing commas.
- Judge each composite literal independently. Keep it on one line when it fits, even inside a multiline call or outer literal. If the literal itself needs wrapping, put one field or element per line throughout. Never pack several fields onto each of several lines.

```go
client := dial(
	ctx,
	Options{Address: addr, Timeout: timeout},
)

opts := Options{
	Address:        addr,
	Timeout:        timeout,
	RetryLimit:     retries,
	InitialBackoff: initialBackoff,
	MaxBackoff:     maxBackoff,
	TLSConfig:      tlsConfig,
}
```

Review the formatted diff for these rules and unrelated churn. When reviewing someone else's changes, use `gofumpt -extra -d <files>` to inspect formatting without writing.

## Establish compatibility

Read the owning module's `go.mod` and check CI, build tags and any promised minimum. From the target package, `go list -m -f '{{.Path}} {{.GoVersion}}'` and `go version` help distinguish the module language version from the selected toolchain. A newer toolchain or workspace alone does not raise the module's language version or the minimum standard library you can assume. Keep the existing floor unless asked to change it.

Each section gives the first stable release for the features it introduces. Start at the project's minimum supported version and scan **toward earlier releases** for relevant idioms. For unfamiliar or newer operations, check `go doc` and the corresponding [release notes](https://go.dev/doc/devel/release). Local docs describe the selected toolchain.

| Task | Relevant releases |
| --- | --- |
| Goroutines and shared state | 1.25, 1.22, 1.21, 1.20, 1.19 |
| Designing APIs with generics and iterators | 1.23, 1.18 |
| Iteration and collections | 1.24, 1.23, 1.22, 1.21, 1.18 |
| Text parsing | 1.27, 1.24, 1.20, 1.18 |
| Errors and cancellation | 1.26, 1.21, 1.20 |
| Tests and benchmarks | 1.25, 1.24, 1.18 |

## Go 1.27 — Splitting at the last separator

Use `strings.CutLast` or `bytes.CutLast` when both sides of the final separator matter. Check the returned boolean to distinguish an absent separator from an empty suffix.

## Go 1.26 — Typed errors and initialized pointers

- Use `pathErr, ok := errors.AsType[*fs.PathError](err)` for typed extraction. Keep `errors.Is` for sentinels.
- Use `new(expr)` for a pointer to an initialized copy. Keep `&x` when identity matters.

## Go 1.25 — Joining goroutines and testing concurrency

When the caller just needs to join goroutines, use `sync.WaitGroup.Go`.

```go
var wg sync.WaitGroup
for i := range jobs {
	wg.Go(func() { results[i] = run(jobs[i]) })
}
wg.Wait()
```

Here `results` is preallocated with one slot per job and `run` must not panic. Call `wg.Go` directly before waiting on an empty group. It starts the goroutine and accounts for completion. Avoid an outer `go` or a manual `Done`. Below 1.25, call `Add` before launch and defer `Done` inside. Keep manual counting when completion belongs to a separate event.

Preserve concurrency limits, cancellation and error propagation. Use an existing `errgroup.WithContext` for first-error cancellation when workers observe the context. A wait group alone supplies none of these semantics.

Use `testing/synctest` for self-contained concurrent tests. Inside `synctest.Test`, use `synctest.Wait()` to wait until other goroutines in the bubble are durably blocked. External I/O needs separate synchronization.

## Go 1.24 — Text iterators, JSON and testing

- For a single pass use `strings.SplitSeq`, `FieldsSeq` or `Lines` and their `bytes` equivalents. `Lines` retains line endings.
- JSON's `omitzero` respects `IsZero` and can omit a zero time. Check the wire contract before replacing `omitempty`, especially for empty slices and maps.
- Use `t.Context()` for work that should be cancelled before cleanup and `for b.Loop() { ... }` for sequential benchmarks.

## Go 1.23 — Designing iterator APIs

When a consumer only needs to walk values once, prefer accepting `iter.Seq[T]` or `iter.Seq2[K, V]` over requiring the owning object or making callers build a slice. Choose a concrete element type when the operation depends on domain behaviour.

Name producer methods for what they yield, such as `queue.ReadyJobs()`, `graph.Neighbors(id)` or `catalog.Products()`. Avoid a blanket `Iter()`. Use `All()` when the receiver makes the elements obvious, or name the order when that distinguishes traversals.

```go
func (q *Queue) ReadyJobs() iter.Seq[*Job] {
	return func(yield func(*Job) bool) {
		for _, job := range q.jobs {
			if job.Ready() && !yield(job) {
				return
			}
		}
	}
}

func dispatch(jobs iter.Seq[*Job]) error {
	for job := range jobs {
		if err := job.Start(); err != nil {
			return err
		}
	}
	return nil
}
```

Pass the sequence directly as `dispatch(queue.ReadyJobs())`. The same consumer accepts `dispatch(slices.Values(batch))`. If starting a job fails, returning from the loop stops the producer before it checks the next job.

Range directly over a local slice or map. Keep a slice parameter when the operation needs indexing or in-place mutation. A lazy traversal can observe later changes, so preserve snapshot semantics when callers rely on them.

Return immediately when `yield` returns false, including through nested walks. Defer resource cleanup inside the iterator and document single-use sources. Preserve any error and close contract. For lockstep consumption with `iter.Pull`, defer `stop()`. Keep channels when the producer actually runs independently.

Use `slices.Sorted(maps.Keys(m))` for ordered keys. Map traversal itself remains unordered. Use `slices.Collect` when a consumer needs a slice, `slices.Backward` for reverse traversal and `slices.Chunk` for batches that may share storage.

## Go 1.22 — Loops and HTTP routing

- Use `for range n` or `for i := range n` for a count.
- Loop variables declared with `:=` are per iteration. Drop redundant `x := x` captures, including in parallel subtests. Variables assigned with `=` remain shared. Use `&items[i]` when the pointer must address the original element.
- Check `http.ServeMux` method patterns such as `GET /items/{id}` with `r.PathValue("id")` before adding a router. Preserve established routing contracts.

## Go 1.21 — Collections, synchronization and logging

- Prefer `slices.Contains`, `IndexFunc`, `SortFunc` with `cmp.Compare`, `maps.Copy` and `maps.Clone` over handwritten equivalents. Preserve stable ordering where required. Clones are shallow, `slices.Equal` treats nil and empty alike, and `slices.Delete` mutates the backing array. Keep its returned slice.
- Use `min`, `max` and `clear` where their semantics fit. Clearing a slice zeroes its elements and preserves its length.
- Use `sync.OnceFunc`, `OnceValue` or `OnceValues` only when caching the first outcome, including an error or panic, is intended.
- `context.WithoutCancel` drops both cancellation and deadline. Give detached work an explicit lifetime.
- Check `log/slog` before adding a structured logging dependency. Preserve existing logging contracts.

## Go 1.20 — Error causes and affixes

- Use `errors.Join` or multiple `%w` verbs when callers should be able to match each cause.
- Use `context.WithCancelCause` and `context.Cause` when callers need the reason for cancellation.
- Use `strings.CutPrefix` or `strings.CutSuffix` when checking and removing an affix together.

## Go 1.19 — Typed atomics

Use typed atomics such as `atomic.Bool` for independent state. Keep a lock around invariants spanning fields.

## Go 1.18 — Generics, splitting and fuzzing

Use a type parameter when the signature needs to preserve a relationship between types. For example, a lookup can return the same element type the caller supplied without a type assertion.

```go
func firstMatch[T any](items []T, matches func(T) bool) (T, bool) {
	for _, item := range items {
		if matches(item) {
			return item, true
		}
	}
	var zero T
	return zero, false
}
```

Here `T` ties the slice, predicate and result together. The predicate owns the matching rule, so `T` needs no methods. Use a small ordinary interface when a function only calls methods and callers gain nothing from preserving the concrete type.

- Choose the weakest constraint that supports the implementation. Use `any` for unrestricted elements and `comparable` for map keys or equality. Prefer signatures that let callers infer type arguments.
- Use `S ~[]E` when a function should accept and return the caller's named slice type. A plain `[]E` usually suffices for reading elements.

### Parsing and testing

- Use `strings.Cut` or `bytes.Cut` for a single split at the first separator.
- Use native fuzz targets for input invariants.

## Verification

With a Go 1.26+ toolchain, preview `go fix -diff ./path/to/package` on touched packages. Inspect the patch even on nonzero exit, which can mean differences. Apply only relevant changes. Run focused tests and `go vet` as appropriate. Exercise early break and cleanup for iterators, and use `go test -race` for concurrent changes where supported. Verify compatibility on the minimum toolchain when available.
