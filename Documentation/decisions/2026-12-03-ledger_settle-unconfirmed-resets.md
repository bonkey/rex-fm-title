---
title: Settle an unconfirmed label reset from the label it replaced
id: 2026-12-03-ledger
date: 2026-12-03
areas: [label, state]
references: [2026-12-03-inkwell, 2026-12-03-thimble]
tldr: The pending journal records the live label a write replaces, so a reset whose reply or readback was lost is recognised instead of protected as a manual rename.
---

## Context

An empty label makes Rex restore the name it chose when it created the session, and no Rex API reports that name in advance. When the `session.set_label` reply or the follow-up `session.list` failed, the journal held `written=""`. The next helper saw the restored name, discarded the journal and protected the name as a manual rename, which blocked every later base update.

## Decision

`label.lua` journals `{ state, replaces }`, where `replaces` is the live label the write overwrites. On recovery, a journal with an empty `written` whose session label no longer equals `replaces` takes the live label as the restored name and publishes it as confirmed. Otherwise the journal publishes when its label matches Rex and is discarded when it does not. Publication saves the state file atomically instead of renaming the journal.

## Alternatives Considered

Rolling back the reset after a lost reply needs another Rex call that can fail the same way. Rex exposes no field for the session's default name, so the helper cannot compare against it directly.

## Consequences

- A reset that Rex applied is recognised after a lost reply or a failed readback, and later base updates proceed.
- A manual rename made after an unconfirmed reset and before the next helper run is taken as the restored name and is not protected.
- Journals in the earlier flat format are discarded.
