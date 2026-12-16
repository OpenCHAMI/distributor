<!--
SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
SPDX-License-Identifier: MIT
-->

# AWS

Two CloudFormation stacks, in the account holding the `openchami.org` hosted zone:

| Template | Creates | Deployed by |
|---|---|---|
| `infrastructure/deployer-role.yaml` | the deployer role, and the permissions boundary for what it creates | an administrator, once |
| `infrastructure/packages-archive.yaml` | the bucket, CloudFront, the certificate, the DNS records, and the publisher | the deployer role, with `infrastructure/deploy.sh` |

## Before you start

- **Account:** the one holding the `openchami.org` zone, so the stack validates its own
  certificate and writes its own DNS records.
- **Region:** `us-east-1`, the only region whose certificates CloudFront accepts. It becomes
  `target.s3.region`, and moving a bucket later means recreating it.
- **OIDC provider:** an account holds one per issuer. If
  `aws iam list-open-id-connect-providers` lists `token.actions.githubusercontent.com`, deploy
  the archive with `CreateOidcProvider=false ExistingOidcProviderArn=<arn>`, and check that the
  provider lists the `sts.amazonaws.com` audience. Otherwise the deploy fails with only
  `AWS::EarlyValidation::ResourceExistenceCheck` to go on.

## Deploying

1. **The deployer role,** as an administrator:

   ```bash
   AWS_REGION=us-east-1 aws cloudformation deploy \
     --template-file infrastructure/deployer-role.yaml \
     --stack-name openchami-packages-deployer \
     --capabilities CAPABILITY_NAMED_IAM \
     --parameter-overrides \
       TrustedPrincipalArns=arn:aws:iam::<account>:user/<you> \
       OrgHostedZoneId=<openchami.org zone ID>
   aws cloudformation describe-stacks --stack-name openchami-packages-deployer \
     --query 'Stacks[0].Outputs' --output table
   ```

   Then set up a profile that assumes the `DeployerRoleArn` output ([access](access.md)).

2. **The archive,** as the deployer role:

   ```bash
   AWS_PROFILE=openchami-packages infrastructure/deploy.sh openchami-packages \
     HostedZoneId=<openchami.org zone ID> \
     PermissionsBoundaryArn=<the deployer stack's PermissionsBoundaryArn output> \
     CreateFallbackIamUser=true
   ```

   `deploy.sh` refuses a certificate setup that can't work, prints the deploy it runs, and
   reports the stack's outputs. If the zone is in another account, request a certificate for
   `packages.openchami.org` in `us-east-1` there, pass `CertificateArn=<arn>` instead of
   `HostedZoneId`, and create the DNS record by hand from the `DistributionDomainName` output.

## After deploying

1. Replace `target` in `config/distributor.yaml` with the `DistributorTargetConfig` output.
2. Mint the publisher's key and set the `AWS_*` secrets ([access](access.md)).
3. Set up the [archive key](../archive-key/README.md) and its secrets.

## Updating and tearing down

- **Updating:** rerun the same deploy. Parameters left out keep their current value.
- **Tearing down:** delete the archive stack, then the deployer stack. The bucket is retained;
  empty and delete it by hand if the archive is really going.

[Back to Deployment](README.md)
