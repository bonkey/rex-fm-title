---
title: Title sessions from a hashed, polled context in-process
id: 2026-12-03-sundial
date: 2026-12-03
areas: [daemon, naming, label]
references: [2026-12-03-thimble]
tldr: daemon.py imports the ported naming modules, hashes the prepared context per session and only calls the model or label.lua when that hash or the resulting name changes.
---

## Context
Rex has no prompt hook like herdr's, so titles must come from polling each session's screen, branch and purpose. Screens change constantly, while the model is slow and a needless rename looks like churn in Rex.

## Decision
`daemon.py` imports `runtime/rex_fm_title` (`prefilter.prepare`, `title.name_for`) instead of spawning `runtime/bin/fm-title`, so it can hash the prepared text, ticket or candidates and mode before any model call. The context goes to the model on stdin only; `cache.json` keeps the hash, the name last written, and a failure count capped at three tries per input. A name equal to the one last written skips `label.lua`; protection relies on the label record's `renamed` flag before the model and on `label.lua`'s drift check at write time (2026-12-03-thimble). Options follow rex-pr-emoji: `setup()` writes `setup-options.json`, which wins over `config.lua` loaded through `rex do load_config.lua --json`.

## Alternatives Considered
- Pipe the context through `runtime/bin/fm-title` per session: keeps one seam, but the daemon could not tell a changed input or a definitive short input from a model failure without preparing the text itself.
- Call `label.lua` with every generated name and let it decide: correct, but one extra `rex do` per changed screen for no visible change.

## Consequences
- `runtime/bin/fm-title` remains the stdin seam for manual use and the ported shell cases; the daemon shares its code, not its process.
- A screen that keeps changing (a clock in the prompt) asks the model on every pass; only whitespace changes are free.
- Tests stub the model through `REX_FM_TITLE_BACKEND` and Rex through `REX_BIN`, and run the real `label.lua` under a host Lua.
