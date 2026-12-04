<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Infrastructure

The production target the distributor publishes into, as CloudFormation.
`deployer-role.yaml` creates the identity that manages it;
`packages-archive.yaml` is the target itself: the archive bucket, a CloudFront distribution serving it over HTTPS on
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

The publisher only accesses S3. Operators use the deployer role for exceptional CloudFront
invalidations. Create the fallback access key outside CloudFormation to keep the secret out of
stack state.

## Who deploys it

`packages-archive.yaml` creates IAM resources, so whoever deploys it holds real
privilege. Rather than run it as an administrator every time,
`deployer-role.yaml` creates a role scoped to this stack's resources, which
maintainers assume. It is the one piece an administrator deploys by hand, once.

Three facts are needed first, all visible in the console:

| Fact | Where |
|---|---|
| Account ID | Top-right account menu, or `aws sts get-caller-identity` |
| Your principal ARN | CloudShell, then `aws sts get-caller-identity` |
| Hosted zone ID | Route 53, then Hosted zones, for `openchami.org` |

### Signing in through IAM Identity Center

If `aws sts get-caller-identity` returns an `assumed-role` ARN containing
`AWSReservedSSO`, sign-in is through Identity Center and there is no IAM user
ARN to name. The underlying role's name carries a hash that changes when its
permission set is re-provisioned, so naming it would break the trust policy
quietly later. Trust the account root and narrow it by pattern instead:

```bash
  --parameter-overrides \
    TrustedPrincipalArns=arn:aws:iam::<account>:root \
    TrustedPrincipalArnPattern='arn:aws:iam::<account>:role/aws-reserved/sso.amazonaws.com/*Administrator*' \
    OrgHostedZoneId=<openchami.org zone>
```

The root principal alone would let any principal in the account that its own
policy permits assume the role, which is why the pattern is not optional here.

Identity Center sets `aws:MultiFactorAuthPresent` only when MFA was actually
used at sign-in. If the account's permission sets don't enforce MFA, leave
`RequireMultiFactorAuth` on and fix the permission set rather than turning the
check off — but if assuming the role fails with an access denied that mentions
no matching policy, that condition is the first thing to check.

### Deploying it

Deploy it in the account holding the zone, from the console (CloudFormation,
Create stack, upload `deployer-role.yaml`) or as an administrator:

```bash
AWS_REGION=us-east-1 aws cloudformation deploy \
  --template-file infrastructure/deployer-role.yaml \
  --stack-name openchami-packages-deployer \
  --capabilities CAPABILITY_NAMED_IAM \
  --parameter-overrides \
    TrustedPrincipalArns=arn:aws:iam::<account>:user/<you> \
    OrgHostedZoneId=<openchami.org zone>
```

Add `DevHostedZoneId=<openchami.dev zone>` only when a sandbox archive is
actually wanted; the role should not be able to write a zone it has no use for.

`aws cloudformation deploy` prints no outputs of its own, so read them back:

```bash
aws cloudformation describe-stacks --stack-name openchami-packages-deployer \
  --query 'Stacks[0].Outputs' --output table
```

`DeployerRoleArn` is the role to assume; `PermissionsBoundaryArn` is what
`packages-archive.yaml` takes as its `PermissionsBoundaryArn` parameter. Both
are derived from `ResourceNamePrefix`, so with the default they are
`<prefix>-deployer` and `<prefix>-publisher-boundary` under
`arn:aws:iam::<account>:role/` and `arn:aws:iam::<account>:policy/`.

Then add the `DeployerRoleArn` to `~/.aws/config`:

```ini
[profile openchami-packages]
role_arn = arn:aws:iam::<account>:role/openchami-packages-deployer
source_profile = <your existing profile>
mfa_serial = <your MFA device arn>
region = us-east-1
```

What the role may do is bounded three ways: it only touches stacks, buckets and
IAM names beginning with `ResourceNamePrefix`; it only writes DNS in the zones
named above; and it may only create principals carrying the
`PermissionsBoundaryArn` the same stack creates, which caps them at object
access to the archive bucket. That last one matters: without it, permission to
create a role is permission to create a better one and assume it.

Assuming the role requires MFA by default, so it cannot be used from CI. That is
deliberate: the distributor's own publishing identity is the OIDC role the
archive stack creates, not this one.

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
  issuer, and any account that already uses GitHub Actions probably has it:

  ```bash
  aws iam list-open-id-connect-providers
  ```

  If `token.actions.githubusercontent.com` is listed, deploy with
  `CreateOidcProvider=false ExistingOidcProviderArn=<that arn>`. Skipping this
  fails the changeset before anything is created, with only
  `[AWS::EarlyValidation::ResourceExistenceCheck]` to go on — neither
  `describe-change-set` nor `describe-stack-events` says which resource it
  meant, so check the provider first rather than working backwards from that.

  Confirm the existing provider lists `sts.amazonaws.com` as an audience
  (`aws iam get-open-id-connect-provider --open-id-connect-provider-arn <arn>`),
  since the publisher role's trust policy requires it. Its thumbprints do not
  matter: IAM no longer validates them for well-known providers like GitHub.

## A second archive, later

Only the `openchami.org` archive is deployed. `openchami.dev` is a separate
hosted zone, so the same template can stand up a throwaway archive there when
the scheduled integration mirror ([#16](https://github.com/OpenCHAMI/distributor/issues/16))
is picked up, and the suites stop needing a hand-made test bucket:

```bash
AWS_PROFILE=openchami-packages infrastructure/deploy.sh openchami-packages-sandbox \
  DomainName=packages.openchami.dev \
  BucketName=openchami-packages-sandbox \
  HostedZoneId=<openchami.dev zone>
```

Give it its own stack and bucket rather than a prefix in this one: a sandbox
that can only write its own bucket cannot corrupt the real archive's metadata.
Note that the whole `.dev` TLD is HSTS-preloaded, so a plain `http://` link to
it will never work; the distribution redirects to HTTPS anyway, and dnf and apt
don't care.

## Deploying the archive

The common case, as the deployer role, in `us-east-1`:

```bash
AWS_PROFILE=openchami-packages infrastructure/deploy.sh openchami-packages \
  HostedZoneId=<the openchami.org zone id> \
  PermissionsBoundaryArn=<the PermissionsBoundaryArn output>
```

`PermissionsBoundaryArn` is required as the deployer role and optional as an
administrator; the role may only create principals that carry it.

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

### An access key for the GitHub secrets

The distributor's workflows read `AWS_ACCESS_KEY_ID` and
`AWS_SECRET_ACCESS_KEY` today, so this is the path that works without touching
them. Deploy with the user turned on, then mint its key:

```bash
... CreateFallbackIamUser=true PermissionsBoundaryArn=<the boundary output>

aws iam create-access-key --user-name openchami-packages-publisher-fallback
```

The secret is shown once. Put the pair in the repository's secrets and keep no
other copy.

What that key can do is five S3 actions on the archive bucket, and nothing else:

| | |
|---|---|
| Can | list, read, write and delete objects in the archive bucket |
| Cannot | the website bucket, any other bucket, Route 53, CloudFront, ACM, IAM |

The "cannot" half is enforced twice over. The policy grants nothing outside the
archive bucket, and it also *denies* everything but those five actions, plus any
S3 action outside that bucket. The denies are the part that matters for a
credential living in CI: an allow-list stops holding the moment someone
attaches a second policy to the user, whereas a deny beats every allow in every
policy, permanently. So this key cannot reach the website or the DNS zones even
if it were later granted administrator access by mistake.

Passing `PermissionsBoundaryArn` adds a third layer, capping the user before its
policies are even evaluated. It is worth doing for a CI credential: the boundary
comes from `deployer-role.yaml`, which costs nothing to deploy for its sake
alone.

Two consequences of the denies worth knowing: the key cannot create a CloudFront
invalidation, which publishing does not need since metadata expires on its own;
and it cannot read its own IAM policies, so `aws iam get-user` from CI will fail.

### Moving to OIDC later

Once the workflows can be changed, the role removes the long-lived credential
entirely. Each job that touches the bucket needs `id-token: write` and a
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

The role carries the same policy, and so the same denies. When it is in use,
delete the key, redeploy with `CreateFallbackIamUser=false`, and the user goes
with it.

### Tightening the trust later

`GitHubSubjectClaim` defaults to `ref:refs/heads/main`, which admits any
workflow running on `main`. Moving publishing behind a protected GitHub
Environment and redeploying with
`GitHubSubjectClaim=environment:<name>` narrows that to jobs that cleared the
environment's reviewers.

## Cache migration

Before relying on RPM revalidation on an archive that previously served RPMs as immutable,
ensure existing `rpm/packages/` objects carry `public,max-age=0,must-revalidate`. A rekey
updates the headers on the RPMs it rewrites. Verify the headers for RPMs the run skips and
update any that still carry the old header, preserving bytes and other object metadata.
Use the deployer or an authorized operator to invalidate `/rpm/packages/*` after the headers
are in place. Check public RPM and metadata responses after the invalidation completes.
Clients or intermediate proxies that already cached immutable responses may need their
caches cleared.

## Recovery

- **Bad metadata published.** The next poll retries interrupted work that was never recorded.
  If published metadata disagrees with recorded state, use the
  [state recovery procedure](../docs/design/state.md). Use retained object versions for
  investigation. An isolated metadata restore can leave the package index inconsistent with
  the recorded state and the packages on disk.
- **Emergency package withdrawal.** Run the distributor's prune workflow first. Invalidate the
  affected package URLs and index paths through CloudFront if they must stop serving before the
  cache expires. Copies already downloaded by clients remain outside CloudFront's control.
- **Stack deleted.** The bucket is `Retain`, so the archive survives. The
  distribution and the role do not; redeploying makes new ones, and the new
  distribution's domain means the DNS record and the role ARN both have to be
  re-pointed.
