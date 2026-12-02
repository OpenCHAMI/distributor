<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Infrastructure

The production target the distributor publishes into, as one CloudFormation
stack: the archive bucket, a CloudFront distribution serving it over HTTPS on
`packages.openchami.org`, and the GitHub OIDC role the publishing workflows
assume. [Deployment](../docs/operations/deployment.md) describes what the
distributor needs of a target; this builds it.

Nothing is deployed yet. Until it is, `config/distributor.yaml` carries a
placeholder bucket and every poll fails at its keys job
([#10](https://github.com/OpenCHAMI/distributor/issues/10)).

```text
publish / prune / rekey  --(assume role via OIDC)-->  S3 bucket
                                                        |
                             CloudFront (HTTPS, custom domain, honors Cache-Control)
                                                        |
                                                 dnf / apt clients
```

## What it creates

| Resource | Why |
|---|---|
| S3 bucket | The [target layout](../docs/design/target-layout.md). Versioned, encrypted, private. Retained if the stack is deleted. |
| Bucket policy | Read access for this distribution only, and a blanket deny on plaintext requests. |
| Origin access control | Lets the distribution read the bucket without the bucket being public. |
| Cache policy | `MinTTL` 0 and `MaxTTL` a year, so the origin's `Cache-Control` decides every object's lifetime. |
| ACM certificate | HTTPS on the custom domain. Only when the hosted zone is in the same account. |
| CloudFront distribution | HTTPS on a custom domain, which S3 website endpoints can't give. |
| Route 53 A and AAAA records | Point the hostname at the distribution. Only with a hosted zone. |
| GitHub OIDC provider | Lets the workflows exchange their token for credentials. Skippable if one exists. |
| Managed policy | `s3:ListBucket`, `s3:GetBucketLocation`, and `GetObject`/`PutObject`/`DeleteObject`. Nothing else. |
| Publisher role | Assumed by workflows in `OpenCHAMI/distributor` running on `main`. |
| IAM user | Optional fallback for the static-key path. Off by default, and no access key is created. |

Two things it deliberately does not create: a `cloudfront:CreateInvalidation`
permission, because the cache policy honors the origin's `Cache-Control` and
metadata expires on its own; and an access key, because CloudFormation would
expose the secret in stack state.

## Before deploying

- **Pick the account.** It should be the one holding the `openchami.org` Route 53
  hosted zone, so the stack can validate its own certificate and write its own
  DNS records. The zone's account is not necessarily the one that publishes the
  website.
- **Pick the region, and keep it.** It becomes `target.s3.region`, and moving a
  bucket later means recreating it. `us-east-1` matches the config default and
  is the only region whose ACM certificates CloudFront accepts, so deploying
  there keeps the stack self-contained.
- **Check for an existing OIDC provider.** An account holds at most one per
  issuer: `aws iam list-open-id-connect-providers`.

## Deploying

The common case, in the zone's account, in `us-east-1`:

```bash
AWS_REGION=us-east-1 infrastructure/deploy.sh openchami-packages \
  HostedZoneId=<the openchami.org zone id>
```

If the hosted zone is in another account, request a certificate for
`packages.openchami.org` in `us-east-1` there, then pass it and create the DNS
record by hand from the `DistributionDomainName` output:

```bash
AWS_REGION=us-east-1 infrastructure/deploy.sh openchami-packages \
  CertificateArn=arn:aws:acm:us-east-1:<account>:certificate/<id>
```

If the GitHub OIDC provider already exists:

```bash
... CreateOidcProvider=false ExistingOidcProviderArn=<arn>
```

The script refuses a deployment whose certificate could not work, prints the
`aws cloudformation deploy` it runs, and reports the stack's outputs. Rerunning
it applies a changed template; parameters left out keep their current value.

## After deploying

1. Replace the placeholder target in `config/distributor.yaml` with the
   `DistributorTargetConfig` output.
2. Replace `<base URL>` in [dnf](../docs/using/dnf.md) and
   [apt](../docs/using/apt.md) with the `RepositoryBaseUrl` output. Metadata uses
   relative paths, so only the client docs carry the domain.
3. Set the repository variable `AWS_ROLE_ARN` to the `PublisherRoleArn` output.
4. Create the archive key and its secrets
   ([#15](https://github.com/OpenCHAMI/distributor/issues/15)). Publishing stays
   blocked until they exist, whatever the infrastructure does.

### The workflow change OIDC needs

`_publish.yml`, `_prune.yml` and `rekey.yml` read
`AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` today. To use the role instead,
each job that touches the bucket needs `id-token: write` permission and a
credentials step before the script runs:

```yaml
permissions:
  contents: read
  id-token: write

steps:
  - uses: aws-actions/configure-aws-credentials@v6
    with:
      aws-region: ${{ vars.AWS_REGION }}
      role-to-assume: ${{ vars.AWS_ROLE_ARN }}
```

The scripts need no change: the action exports the same environment the AWS CLI
already reads. Pin the action by commit SHA, as the repo's other workflows do.
Set `AWS_REGION` as a repository variable too, or read it from the config.

Until that lands, deploy with `CreateFallbackIamUser=true`, mint the key out of
band, and set it as the two secrets:

```bash
aws iam create-access-key --user-name openchami-packages-publisher-fallback
```

Delete the user once the role is in use, and set `CreateFallbackIamUser=false`.

### Tightening the trust later

`GitHubSubjectClaim` defaults to `ref:refs/heads/main`, which admits any
workflow running on `main`. Moving publishing behind a protected GitHub
Environment and redeploying with
`GitHubSubjectClaim=environment:<name>` narrows that to jobs that cleared the
environment's reviewers.

## Recovery

- **Bad metadata published.** The bucket is versioned, so the previous
  `repomd.xml`, `InRelease` or `Release.gpg` is still there. Restore the
  prior version of the metadata *and* its signature together, then let the
  short metadata age expire. Superseded versions are kept for
  `NoncurrentVersionExpirationDays` (30 by default).
- **Clients cached something wrong.** Metadata and keys carry
  `max-age=<metadata_max_age>`, so caches drop them on their own; packages are
  immutable and never need recalling. A CloudFront invalidation is only a way to
  make that happen sooner.
- **Stack deleted.** The bucket is `Retain`, so the archive survives. The
  distribution and the role do not; redeploying makes new ones, and the new
  distribution's domain means the DNS record and the role ARN both have to be
  re-pointed.

## Divergence from the deployment doc

[Deployment](../docs/operations/deployment.md) says objects are publicly
readable, which is what a bucket served directly has to be. This stack puts
CloudFront in front, so the bucket stays private and only the distribution can
read it; clients reach the same objects through the domain. Nothing in the
distributor's own path changes, since it reads and writes with credentials
through the S3 API.
