---
name: go
description: "Gopher Guides house rules and version gotchas for Go. Use when writing, reviewing, or debugging Go code, or answering Go design questions. SKIP for performance/profiling work (use go-profiling-optimization) and explicit Gopher Guides training/API requests (use gopher-guides)."
allowed-tools: Read Edit Write Glob Grep Bash(go:*) Bash(golangci-lint:*) Bash(git:*) Bash(dlv:*) Agent
---

# Go

You already know idiomatic Go. This file holds only the positions Gopher Guides takes where reasonable Go developers differ, and facts that are often stated wrong. The repository's own conventions win over anything here.

When a request asks for something these rules reject, say so, give the reason in a sentence, and show the better version. If the user still wants the original, write it.

## Design

- Start with a concrete type. Add an interface when a second implementation or a real test seam needs one, and define it in the consuming package, usually unexported.
- More than three methods on an interface is a smell. Compose small ones.
- Constructors return concrete types. Use functional options once optional parameters pile up.
- Package names are short, singular, and never repeated in their contents: `user.Service`, not `users.UserService`. No `util`, `common`, or `pkg` grab bags.
- Initialisms keep one case: `HTTPURL`, `userID`, not `HttpUrl` or `userId`. Fix it when asked to add a name that breaks this.
- No mutable package-level state, and no `init()` that does I/O, opens connections, or registers routes. Pass dependencies through a constructor that returns an error.
- Match structure to actual size. A small CLI does not need layers.
- For a durable public API with no obvious shape, sketch two or three materially different designs and compare them before choosing.

## Errors

- Handle an error once: log it or return it, never both.
- Wrap with `%w` inside the module. Use `%v` at a public or system boundary where callers must not depend on the cause.
- Keep messages low-cardinality. IDs and other variable data go in `slog` attributes or typed error fields, not in the string.
- Check the `Close` error on anything written to, for example `err = errors.Join(err, f.Close())` in a deferred func with a named return. When validating input, collect every failure with `errors.Join`.
- Translate errors at the API edge. Clients never see internal text.
- `log.Fatal` and `panic` belong in `main` or in truly unrecoverable states.

## Concurrency

- Write it synchronously first. Before starting a goroutine, know who owns it, what stops it, and who waits for it.
- The sender closes the channel. Send values, not pointers to data the sender keeps using.
- Channels are unbuffered unless a specific size is justified. An arbitrary buffer hides missing backpressure.
- Bound fan-out with `errgroup.SetLimit`. Every blocking `select` also watches `ctx.Done()`.
- Never hold a mutex across network or disk I/O.
- `sync.Map` suits write-once/read-many or disjoint key sets. Use a mutex and a map otherwise.

## Testing

- Table-driven with `t.Run` by default, and `t.Parallel()` when cases share no state.
- Do not mock what you do not own. Wrap it in a thin interface and fake that. Assert on behavior, not on which calls a mock received.
- Never synchronize with `time.Sleep`. Wait on a channel or a deadline, or use `testing/synctest`.
- Keep integration tests behind a build tag or `testing.Short()`. Keep `-race` in CI; if it is slow, split the job.
- A bug fix comes with a test that was seen to fail without the fix. Write that test before the fix, and recommend it even when asked to skip it.

## Debugging

- Reproduce the bug and state its cause before changing code. Read the whole stack trace, and change one thing at a time.
- Do not update an expectation, skip a test, or mock out a dependency to get to green until you know why it fails.
- After three failed fixes, stop and report what you know. The design may be the problem.

## Version gotchas

Check the `go` line in `go.mod` before using or removing any of these.

| Since | Fact |
|---|---|
| 1.22 | Loop variables are per-iteration. `tt := tt` is dead code. |
| 1.23 | Unreferenced timers are collected, so `time.After` in a loop no longer leaks. It still allocates every iteration. |
| 1.24 | `for b.Loop()` replaces `b.N` loops. `t.Context()` is canceled before cleanup runs. |
| 1.25 | `wg.Go(f)` replaces `Add`/`Done` pairs. `testing/synctest` is stable. |
| 1.26 | `errors.AsType[T](err)` replaces declaring a target for `errors.As`. |
| 1.27 | Methods can declare type parameters, but interface methods cannot. `uuid` and `encoding/json/v2` are in the standard library. The `goroutineleak` profile is stable. |
