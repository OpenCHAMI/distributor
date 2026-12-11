<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Pruning

Prune removes what shouldn't be published any more, one job per format (`scripts/prune.sh`). It
only removes, runs on every poll, and works from state alone, so a rerun is always safe.

It removes three kinds of package:

| Kind | Rule | Recorded as | File deleted |
|---|---|---|---|
| Denied | admitted with a repo key in its repo's `deny` (all of them, or those admitted at or after `since`) | `pruned`, `denied repo key <fingerprint>` | right away |
| Retention | dropped by the [retention](retention.md) policy, over what's left | `prune_scheduled` with `delete_after`, then `pruned` | after the delay |
| Earlier copies | files on the target holding an older copy of a listed package: an rpm before rekey or a retried publish signed it again | nothing | after the delay |
| Orphans | other files on the target that state doesn't list, left by a run that died mid-publish or a state reset | nothing (they were never in state) | right away |

It rewrites the metadata without them first, and only then deletes files, so metadata never
points at a missing file.

A file stays `removal_delay` seconds after the metadata stops listing it, so clients and caches
holding the older metadata can still fetch it:

- **Retention:** the package is recorded `prune_scheduled`, with `delete_after`; the first prune
  after that deletes the file and records it `pruned`.
- **Earlier copies:** deleted once the delay has passed since the current copy was written, which
  is when the metadata moved to it.
- **Superseded metadata files** (rpm `repodata/`, apt `by-hash/`): deleted once the delay has
  passed since the next metadata write.
- **Denied and orphans:** right away. A denied key's packages shouldn't stay reachable, and
  orphans were never published.

The delay must be longer than `metadata_max_age` (unless that's 0), so a file outlives every
cached copy of the metadata listing it; the config fails to load otherwise.

`since` limits only what prune removes. Admission rejects every new release signed with a denied
key, whatever `since` says ([admission](admission.md)).

A failing prune is retried by the next poll; two failures in a row open a `Prune failing` issue
([issues](../operations/issues.md)).

Accepted costs of keeping publish and prune separate: metadata is rewritten and re-signed twice
when something is pruned, a superseded patch stays listed until the same run's prune, and an older
patch that arrives late is published and then pruned.

[Back to Design](README.md)
