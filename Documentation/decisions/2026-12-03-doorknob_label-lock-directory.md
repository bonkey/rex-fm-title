---
title: Serialize label updates with a lock directory
id: 2026-12-03-doorknob
date: 2026-12-03
areas: [label, state]
references: [2026-12-03-turnstile, 2026-12-03-thimble]
tldr: label.lua serializes each session's read/modify/write with an atomic mkdir lock run through rex.exec, because Rex scripts cannot call io.popen or os.execute and Lua 5.1 has no exclusive open.
---

## Context
Three plugins update the same `~/.local/state/rex/labels/<session-id>.json` and the same Rex session label, from separate `rex do` processes. Lua 5.1 has no file locking or exclusive create, and Rex scripts may not use `io.popen` or `os.execute`.

## Decision
`label.lua` takes `<state file>.lock` with `rex.exec{"mkdir", lock}`, retries 100 times with `rex.exec{"sleep", "0.05"}` between tries, and removes it with `rmdir` after the update, including when the update raises. The state file is written to `<state file>.tmp` and renamed over the original. The live label is read from `session.list`, and `session.attach` precedes `session.set_label` so the call works from a connection not yet attached to that session.

## Alternatives Considered
No other approaches were evaluated.

## Consequences
- A killed writer leaves a stale lock; updates of that session then fail with `label lock busy` until someone runs `rmdir` on it (documented in the README).
- Each update spawns at least two short processes (`mkdir`, `rmdir`).
- Writers that skip `label.lua` are not serialized.
