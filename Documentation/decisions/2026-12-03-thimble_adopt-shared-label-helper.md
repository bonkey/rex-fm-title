---
title: Adopt the shared label.lua from rex-pr-emoji
id: 2026-12-03-thimble
date: 2026-12-03
areas: [label, state]
references: [2026-12-03-turnstile, 2026-12-03-ledger]
tldr: label.lua is now a byte-for-byte copy of rex-pr-emoji's shared helper, so this plugin locks and stores session labels exactly as the other slot writers do.
---

## Context
rex-pr-emoji and rex-stack-icon shipped their own root `label.lua` while this branch was in flight. Both lock a session with the `<id>.json.lock` directory. This branch used a Perl `flock` on `<id>.json.lockfile` (2026-12-03-turnstile) and its own `<id>.json.pending` journal (2026-12-03-ledger). The locks never excluded each other, and the journal format clashed with rex-stack-icon's. A concurrent write by another plugin could then be taken for a manual rename. The ticket says to copy a shared helper verbatim once one ships.

## Decision
The root `label.lua` is copied byte-for-byte from bonkey/rex-pr-emoji main (6a4f5e4), and callers use its `update(session_id, slot, value)` entry point. The two sibling helpers differ; rex-pr-emoji's is the one whose header declares itself the shared copy, so it wins. The stub harness (`tests/stub_rex.lua`) now provides the APIs the shared helper calls: `rex.session.view`, `rex.session.set_label`, `rex.exec` and `rex.json`. Its `sleep` returns at once so lock waits cost no real time. This supersedes 2026-12-03-doorknob, 2026-12-03-turnstile, 2026-12-03-inkwell and 2026-12-03-ledger.

## Alternatives Considered
- Keep this branch's helper and switch it to the mkdir lock: still a second implementation that drifts from the siblings, and the ticket asks for a verbatim copy.
- Copy rex-stack-icon's helper: it does not declare itself the shared copy, and it differs from rex-pr-emoji's.

## Consequences
- Fixes to label composition land in rex-pr-emoji first, then get copied here unchanged.
- A Rex reply lost after a successful rename is no longer journalled; the next update compares the live label against `written` as the shared helper does.
- The result is `{ label, changed }`; a protected base update returns `changed = false` with no separate `protected` status.
- The rex-stack-icon and rex-pr-emoji copies still differ. Aligning them is outside this repository.
