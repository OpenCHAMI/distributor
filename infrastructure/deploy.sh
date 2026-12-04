#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# Deploys packages-archive.yaml and prints the stack's outputs.
#
#   deploy.sh <stack-name> [Key=Value ...]
#
# Key=Value pairs are passed through as parameter overrides, e.g.
# HostedZoneId=Z123 or CreateFallbackIamUser=true. Parameters left out keep the
# template's defaults, and on a redeploy keep their current value.
#
# Uses your AWS CLI credentials, which need permission to create S3, CloudFront,
# ACM, Route 53 and IAM resources (AWS_PROFILE picks a profile). The stack's
# region must match target.s3.region in config/distributor.yaml; AWS_REGION or
# the profile sets it.
#
# Standalone on purpose: it does not source scripts/lib, because it runs from an
# operator's workstation to create the infrastructure the rest of the repo needs.
set -uo pipefail
# The AWS CLI pages any output on a terminal; nothing here needs it.
export AWS_PAGER=""

TEMPLATE="$(dirname "$0")/packages-archive.yaml"
# CloudFront only accepts certificates from us-east-1, so a stack in any other
# region cannot request its own and must be given one.
CERTIFICATE_REGION="us-east-1"
# The template names its role, managed policy and user, which needs the
# stricter of the two IAM capabilities.
CAPABILITIES="CAPABILITY_NAMED_IAM"

################################################################################
# Writes a message to stderr.
# Arguments:
#   The message words.
# Outputs:
#   The message on stderr.
################################################################################
info() {
  printf '%s\n' "$*" >&2
}

################################################################################
# Writes a message to stderr and ends the run.
# Arguments:
#   The message words.
# Outputs:
#   The message on stderr.
# Returns:
#   Never; exits 1.
################################################################################
fatal() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

################################################################################
# The region the AWS CLI will actually use, in the CLI's own order of
# precedence. `aws configure get region` cannot answer this on its own: it reads
# only the config file, so an AWS_REGION overriding the file would go unseen and
# the checks below would judge the wrong region.
# Globals:
#   AWS_REGION, AWS_DEFAULT_REGION.
# Outputs:
#   The region on stdout, or nothing when none is set anywhere.
################################################################################
resolve_region() {
  if [[ -n "${AWS_REGION:-}" ]]; then
    printf '%s\n' "${AWS_REGION}"
  elif [[ -n "${AWS_DEFAULT_REGION:-}" ]]; then
    printf '%s\n' "${AWS_DEFAULT_REGION}"
  else
    aws configure get region
  fi
}

################################################################################
# Ends the run unless the AWS CLI is installed with working credentials.
# Returns:
#   0, or never when either check fails.
################################################################################
abort_unless_aws_ready() {
  command -v aws > /dev/null 2>&1 ||
    fatal "the aws CLI is required"
  aws sts get-caller-identity > /dev/null 2>&1 ||
    fatal "the aws CLI has no working credentials (aws configure, or set AWS_PROFILE)"
}

################################################################################
# Ends the run when the stack would request a certificate outside the only
# region CloudFront accepts one from. Deploying elsewhere is fine as long as the
# certificate is created separately in us-east-1 and passed in.
# Arguments:
#   Region, then the parameter overrides.
# Returns:
#   0, or never when the combination cannot work.
################################################################################
abort_if_certificate_region_wrong() {
  local region="$1" override
  shift
  if [[ "${region}" == "${CERTIFICATE_REGION}" ]]; then
    return 0
  fi
  for override in "$@"; do
    # A certificate supplied by arn was created elsewhere, and an empty
    # hostname means no alias and so no certificate at all.
    case "${override}" in
      CertificateArn=?*) return 0 ;;
      DomainName=) return 0 ;;
    esac
  done
  fatal "this stack is deploying to ${region}, where CloudFront cannot use a certificate" \
    "it requests; create one in ${CERTIFICATE_REGION} and pass CertificateArn=<arn>, pass" \
    "DomainName= to serve on the CloudFront domain, or deploy to ${CERTIFICATE_REGION}"
}

################################################################################
# Creates or updates the stack. Reports no change as success, because the CLI
# treats an empty changeset as a failure.
# Arguments:
#   Stack name, then the parameter overrides.
# Returns:
#   0, or 1 when the deployment failed.
################################################################################
deploy_stack() {
  local stack="$1" output
  shift
  local overrides=("$@")
  local command=(aws cloudformation deploy --template-file "${TEMPLATE}" --stack-name "${stack}"
    --capabilities "${CAPABILITIES}" --no-fail-on-empty-changeset
    --tags application=openchami-distributor)
  if [[ "${#overrides[@]}" -gt 0 ]]; then
    command+=(--parameter-overrides "${overrides[@]}")
  fi
  if ! output="$("${command[@]}" 2>&1)"; then
    printf '%s\n' "${output}" >&2
    return 1
  fi
  printf '%s\n' "${output}" >&2
  return 0
}

################################################################################
# Prints the stack's outputs, one per line, as "Key<tab>Value".
# Arguments:
#   Stack name.
# Outputs:
#   The outputs on stdout.
# Returns:
#   0, or 1 when they could not be read.
################################################################################
report_outputs() {
  aws cloudformation describe-stacks --stack-name "$1" \
    --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output text
}

main() {
  local stack="${1:-}" region
  if [[ -z "${stack}" ]]; then
    fatal "usage: deploy.sh <stack-name> [Key=Value ...]"
  fi
  shift
  [[ -f "${TEMPLATE}" ]] || fatal "the template ${TEMPLATE} is missing"
  abort_unless_aws_ready
  region="$(resolve_region)"
  [[ -n "${region}" ]] ||
    fatal "no region is set; export AWS_REGION, or give the profile one with" \
      "aws configure set region <region> --profile <profile>"
  abort_if_certificate_region_wrong "${region}" "$@"

  info "deploying ${stack} to ${region}"
  deploy_stack "${stack}" "$@" || fatal "the stack ${stack} was not deployed"
  info "deployed ${stack}; its outputs:"
  report_outputs "${stack}" || fatal "the stack deployed but its outputs could not be read"
}

main "$@"
