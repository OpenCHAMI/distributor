<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Publishing

Publish adds the run's admitted packages to the target, one job per format (`scripts/publish.sh`).
It only adds: it knows nothing about retention or denied keys.

1. Sign each new rpm with the archive key (debs carry no signature). Its path on the target names
   the key and the signed file's sha256 ([target layout](target-layout.md)).
2. Upload the packages, in parallel; filenames are unique per version, so uploads can't collide.
3. Update the metadata without downloading old packages: build metadata for the new packages
   only and merge it with what's on the target (rpm: [createrepo_c](https://github.com/rpm-software-management/createrepo_c)
   and `mergerepo_c`; apt: `apt-ftparchive`, merging `Packages` stanzas). Sign it: `repomd.xml.asc`
   for rpm, `InRelease` and `Release.gpg` for apt. Each `Packages` file goes up under `by-hash/`
   too, before `Release`.
4. Publish `keys/`.
5. Hand record a delta marking each package published, with the key that signed each rpm and the
   signed file's sha256.

Why it's safe to retry:

- **Packages before metadata.** Metadata never points at a file that isn't there yet.
- **Idempotent merge.** Before merging, entries with the same filename as an incoming package are
  dropped, wherever they point, so a retry replaces them instead of listing them twice. A retried
  rpm is signed again, so it gets a new path; prune deletes the earlier copy
  ([pruning](pruning.md)).
- **Signatures last.** For rpm, the signature is uploaded before `repomd.xml`, so between the two
  writes dnf sees a mismatch and fails closed instead of reading a list that points at missing
  files. The worst case on apt is `Packages` updated but `Release` not, which breaks `apt update`
  until the next run.

[Back to Design](README.md)
