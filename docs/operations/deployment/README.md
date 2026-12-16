<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Deployment

The distributor publishes into a private S3 bucket, served by CloudFront on
`packages.openchami.org`. `infrastructure/` defines both as CloudFormation.

```mermaid
flowchart LR
  W[workflows] -- S3 API --> B[(private bucket)]
  B -- origin access control --> C[CloudFront, packages.openchami.org]
  C --> U[dnf / apt clients]
```

## Bucket

- Private: only the distribution reads it. Retained if its stack is deleted.
- Holds the [target layout](../../design/target-layout.md).
- Uploads set `Cache-Control` per object, since S3 has no bucket-wide default: packages and
  by-hash indices `public,max-age=<package_max_age>,immutable` (they never change), other metadata and
  keys `public,max-age=<metadata_max_age>,must-revalidate`.
- A file the metadata stops listing stays `removal_delay` seconds, for clients holding the older
  metadata ([pruning](../../design/pruning.md)).

## CDN and domain

- Honors the bucket's `Cache-Control`: no minimum, `package_max_age` at most.
- `metadata_max_age` is 300: an edge may serve metadata and keys up to 5 minutes older than the
  bucket's. Older metadata still resolves, since by-hash indices never change and files outlive
  it by `removal_delay`.
- No invalidation: nothing needs one, and the publisher can't create one.
- Metadata uses relative paths, so the domain appears only in client setup
  ([using](../../using/README.md)).

## Settings and secrets

| Name | Kind | Used by | What | Set from |
|---|---|---|---|---|
| `target.s3` | config | publish, prune, rekey | `bucket`, `region`, `metadata_max_age`, `package_max_age`, `removal_delay`; `endpoint` for services other than AWS | the `DistributorTargetConfig` output |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | secret | publish, prune, rekey | the publisher's key: `s3:GetObject`, `s3:PutObject`, `s3:DeleteObject`, and `s3:ListBucket` on the bucket | [access](access.md) |
| `ARCHIVE_GPG_KEY`, `ARCHIVE_GPG_PASSPHRASE` | secret | keys check, publish, prune, rekey, keyring | the [archive key](../archive-key/README.md), armored or base64; the passphrase if it has one | the archive key |
| `MASTER_PUBLIC_ASC`, `MASTER_FPR` | org secret | admit | the root public key and its fingerprint ([trust model](../../design/trust-model.md)) | the root key |

`s3:ListBucket` matters: without it, S3 reports a missing file as access denied rather than
missing, and publish fails instead of starting a repository's metadata fresh.

Each script checks the variables it needs before doing anything, and names every one that's
missing.

## Recovery

- **Stack deleted.** The bucket survives. Redeploy, then re-point the DNS record (when the zone
  is in another account) and the secrets.
- **Anything else.** The next poll redoes an interrupted run. Beyond that, correct or reset
  `state/state.json` and let the polls rebuild ([state](../../design/state.md)). Don't restore
  bucket objects by hand: the metadata would no longer match state.

- [AWS](aws.md): deploying the stacks.
- [Access](access.md): the deployer role and the publisher.

[Back to Operations](../README.md)
