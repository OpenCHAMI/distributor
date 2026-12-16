<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# Access

## Deployer role

The role maintainers assume to deploy and update the archive stack, so nobody needs
administrator access for it.

| Limit | |
|---|---|
| Names | only stacks, buckets, and IAM names starting with `ResourceNamePrefix` (`openchami-packages`) |
| DNS | only the zones passed as `OrgHostedZoneId` (and `DevHostedZoneId`) |
| Principals | only creates roles and users carrying its permissions boundary, which caps them at object access to the archive bucket |
| Itself | can't change its own role, its own policy, or the boundary |
| MFA | required to assume it, so CI can't |

**Adding a maintainer:** add their principal ARN to `TrustedPrincipalArns` and redeploy the
deployer stack as an administrator. With IAM Identity Center, trust the account root and narrow
it with `TrustedPrincipalArnPattern` instead (see that parameter's description).

**Assuming it,** through a profile in `~/.aws/config`:

```ini
[profile openchami-packages]
role_arn = arn:aws:iam::<account>:role/openchami-packages-deployer
source_profile = <your profile>
mfa_serial = <your MFA device ARN>
region = us-east-1
```

## Publisher

The workflows publish as the `openchami-packages-publisher-fallback` IAM user, with its access
key in the `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` secrets.

| | |
|---|---|
| Can | list, read, write, and delete objects in the archive bucket |
| Can't | anything else: other buckets, CloudFront (so no invalidations), Route 53, ACM, IAM. Explicit denies enforce it, so a policy attached by mistake can't widen it, and so does the permissions boundary |

**Minting its key:** `aws iam create-access-key --user-name openchami-packages-publisher-fallback`.
The secret is shown once: set the two secrets from it and keep no other copy.

**Rotating its key:**

1. Mint a second key (a user can hold two).
2. Set the two secrets to the new key.
3. Once a poll has succeeded, delete the old key:

   ```bash
   aws iam delete-access-key --user-name openchami-packages-publisher-fallback \
     --access-key-id <old key ID>
   ```

The stack also creates an OIDC role for the workflows (the `PublisherRoleArn` output); they don't
use it yet.

[Back to Deployment](README.md)
