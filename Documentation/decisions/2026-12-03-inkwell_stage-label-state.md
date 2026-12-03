---
title: Stage label state before changing Rex
id: 2026-12-03-inkwell
date: 2026-12-03
areas: [label, state]
references: [2026-12-03-ledger, 2026-12-03-thimble]
tldr: A pending state file lets a subsequent helper finish publishing a Rex label it can confirm.
---

## Context

A Rex label write and a local state file rename can fail independently. When Rex changes first, the confirmed file alone cannot distinguish the helper's label from a manual rename.

## Decision

Under the session lock, `label.lua` stages the proposed state in a pending file before calling Rex and publishes it with an atomic rename after success. It reads back an empty-label reset and stages the actual name Rex chose before publication. A later update publishes pending state when its label matches Rex and discards it when the live label differs.

## Alternatives Considered

Rolling back every file failure would require another Rex call that can also fail. Staging the candidate lets recovery proceed after a normal write even if the original process exits.

## Consequences

- A rejected Rex write leaves the confirmed file intact.
- If Rex accepts a reset and the helper cannot stage the resulting name, it attempts to restore the previous label when Rex still shows the identified reset name.
- An interruption before the reset name can be identified leaves the helper to apply the normal manual-rename protection rules.
