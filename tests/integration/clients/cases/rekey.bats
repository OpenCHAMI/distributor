# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# After a key switch and rekey, dnf installs the re-signed rpm from the bucket, trusting only the
# new archive key: the metadata points at the rpm's new path, and its signature verifies.

setup() {
  source "${BATS_TEST_DIRNAME}/../../lib/harness.sh"
  lifecycle__reset
}

teardown() {
  lifecycle__check_state
}

# Whether a release's rpms are all recorded as signed with a key.
rpms_signed_with() {
  state__has --arg k "$1" --arg f "$2" \
    '.[$k].packages | map(select(.format == "rpm")) | length > 0 and all(.signed_with == $f)'
}

@test "fedora: dnf installs a re-signed rpm with only the new key" {
  local role=fixture repo new dir
  repo="$(settings__get ".repos.${role}.remote")"
  # Under artifacts/, the same path on the host, where the engine mounts from.
  dir="$(settings__get .run.artifacts_dir)/s3-rekey-install"
  crafted__release_create "${role}" v1.0.0 "$(suite__repo_name "${repo}") 1.0.0"
  poll__run > /dev/null
  wait__check "v1.0.0: published" test "$(state__release_status "${repo}" v1.0.0)" = published
  new="$(keys__archive_generate 60d)"
  keys__archive_secret_set "${new}"
  workflow__run rekey.yml > /dev/null
  wait__check "v1.0.0: rpm signed with the new key" rpms_signed_with "${repo}@v1.0.0" "${new}"
  keys__public_write "${new}" "${dir}/keys/archive.asc"
  install__package_dnf "$(settings__get .containers.images.fedora)" "${dir}" \
    "$(settings__get .s3.url)" "$(suite__repo_name "${repo}")"
}
