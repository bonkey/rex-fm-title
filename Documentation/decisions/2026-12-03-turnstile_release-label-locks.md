---
title: Release label locks when their holder exits
id: 2026-12-03-turnstile
date: 2026-12-03
areas: [label, state]
references: [2026-12-03-doorknob, 2026-12-03-thimble]
tldr: A Rex child process holds the session lock until its input closes.
---

## Context

The directory lock in 2026-12-03-doorknob can remain after a writer exits. A new helper needs to proceed after a crash while still waiting for a live writer.

## Decision

`label.lua` starts a Perl child through `rex.exec.start` to acquire an exclusive OS lock on the session's persistent `.lockfile`. The child announces acquisition on stdout and holds the lock while Rex keeps its stdin open. Closing the pipe releases the lock, and the OS releases it if the child is killed. The helper waits for the child's exit and reports release failures.

## Alternatives Considered

Reclaiming a directory lock from a process ID would also require handling process ID reuse and serializing concurrent attempts to reclaim the directory.

## Consequences

- Rex and the headless harness require Perl on PATH.
- The lock file stays in place so writers share the same inode.
- A stale directory from the previous implementation does not obstruct the new lock.
