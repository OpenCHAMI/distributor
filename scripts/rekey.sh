#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# Re-sign a format's published repository with the current archive key, after a key switch.
#
#   rekey.sh <rpm|deb> <outdir>
#
# rpm: re-signs every published rpm whose signed_with isn't the current key, BATCH at a time,
# then its metadata; writes <outdir>/rekey-rpm.json after each batch, so record keeps the
# progress after a failure or timeout and a rerun resumes from state. A re-signed rpm moves to
# the new key's path, so caches never serve its old bytes; the old file is deleted once the batch
# is recorded. deb: re-signs Release (debs carry no signature). Both republish keys/.
#
# Environment: ARCHIVE_GPG_KEY, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY (required);
#   ARCHIVE_GPG_PASSPHRASE (optional).
source "$(dirname "$0")/lib/base.sh"
source "$(dirname "$0")/lib/keys.sh"
source "$(dirname "$0")/lib/package.sh"
source "$(dirname "$0")/lib/metadata.sh"
source "$(dirname "$0")/lib/state.sh"
source "$(dirname "$0")/lib/target.sh"

BATCH=50

################################################################################
# The published rpms not signed with the current archive key.
# Globals:
#   ARCHIVE_FPR (keys__archive_load)
# Outputs:
#   [{release, filename, signed_with}] as JSON on stdout.
################################################################################
rpms_not_signed_with_archive_key() {
  state__json | base__jq -c --arg fpr "${ARCHIVE_FPR}" 'import "state" as state;
    state::published_packages
    | map(select(.format == "rpm" and .signed_with != $fpr) | {release, filename, signed_with})'
}

################################################################################
# Downloads, re-signs, and re-uploads one batch under the current key's path, then rewrites the
# metadata over it. Leaves the old files for resign_rpms to delete once the batch is recorded.
# Globals:
#   ARCHIVE_FPR (keys__archive_load)
# Arguments:
#   <batch json> <work dir>
################################################################################
resign_rpm_batch() {
  local dir="$2" f old new meta
  mkdir -p "${dir}"
  # Both paths: a rerun after an unrecorded batch finds the metadata already at the new one.
  jq -r --arg fpr "${ARCHIVE_FPR}" '.[] | "packages/\(.signed_with)/\(.filename)",
    "packages/\($fpr)/\(.filename)"' <<< "$1" > "${dir}/excludes"
  while IFS=$'\t' read -r f old; do
    old="$(package__target_path rpm "" "${f}" "${old}")"
    new="$(package__target_path rpm "" "${f}" "${ARCHIVE_FPR}")"
    mkdir -p "$(dirname "${dir}/new/${new#rpm/}")"
    target__file_get "${old}" "${dir}/new/${new#rpm/}" \
      || log__fatal "${old} is in state but not on the target"
    keys__rpm_resign "${dir}/new/${new#rpm/}"
  done < <(jq -r '.[] | [.filename, .signed_with] | @tsv' <<< "$1")
  meta="$(metadata__rpm_build "${dir}/meta" "${dir}/new" "${dir}/excludes")"
  while IFS= read -r f; do
    new="$(package__target_path rpm "" "${f}" "${ARCHIVE_FPR}")"
    target__file_put "${dir}/new/${new#rpm/}" "${new}"
  done < <(jq -r '.[].filename' <<< "$1")
  metadata__rpm_write "${meta}"
}

################################################################################
# Deletes a recorded batch's files at their old key's path.
# Arguments:
#   <batch json>
################################################################################
delete_old_rpms() {
  local f fpr
  while IFS=$'\t' read -r f fpr; do
    target__file_delete "$(package__target_path rpm "" "${f}" "${fpr}")"
  done < <(jq -r '.[] | [.filename, .signed_with] | @tsv' <<< "$1")
}

################################################################################
# Re-signs the rpms BATCH at a time, recording each batch in the delta as it lands; with none
# to re-sign, re-signs repomd.xml alone.
# Arguments:
#   <delta file> <work dir>
################################################################################
resign_rpms() {
  local delta="$1" work="$2" todo total i batch
  todo="$(rpms_not_signed_with_archive_key)"
  total="$(jq length <<< "${todo}")"
  log__info "rekey rpm: ${total} package(s) to re-sign with ${ARCHIVE_FPR}"
  for ((i = 0; i < total; i += BATCH)); do
    batch="$(jq -c --argjson i "${i}" --argjson n "${BATCH}" '.[$i:$i + $n]' <<< "${todo}")"
    resign_rpm_batch "${batch}" "${work}/batch-${i}"
    jq --argjson b "${batch}" --arg fpr "${ARCHIVE_FPR}" \
      '.patches += [$b[] + {signed_with: $fpr}]' \
      "${delta}" > "${delta}.tmp" && mv "${delta}.tmp" "${delta}"
    delete_old_rpms "${batch}"
    log__info "rekey rpm: $((i + $(jq length <<< "${batch}")))/${total} re-signed"
  done
  # Nothing to re-sign: still re-sign repomd.xml, which no batch rewrote.
  if [[ "${total}" -eq 0 ]] && target__file_get rpm/repodata/repomd.xml "${work}/repomd.xml"; then
    metadata__rpm_repomd_sign "${work}"
    target__file_put "${work}/repomd.xml.asc" rpm/repodata/repomd.xml.asc
  fi
}

################################################################################
# Re-signs Release (debs carry no signature).
# Arguments:
#   <work dir>
################################################################################
resign_apt_release() {
  local work="$1"
  target__file_get "deb/dists/${SUITE}/Release" "${work}/dist/Release" || return 0
  metadata__apt_release_sign "${work}/dist"
  target__file_put "${work}/dist/Release.gpg" "deb/dists/${SUITE}/Release.gpg"
  target__file_put "${work}/dist/InRelease" "deb/dists/${SUITE}/InRelease"
}

################################################################################
# Re-signs one format, then republishes keys/.
# Arguments:
#   <rpm|deb> <outdir>
################################################################################
main() {
  local fmt="$1" delta work
  base__env_require ARCHIVE_GPG_KEY AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
  mkdir -p "$2"
  delta="$(cd "$2" && pwd)/rekey-${fmt}.json"
  jq -n --arg fmt "${fmt}" '{format: $fmt, patches: []}' > "${delta}"
  keys__archive_load
  work="$(mktemp -d)"
  if [[ "${fmt}" == rpm ]]; then
    resign_rpms "${delta}" "${work}"
  else
    resign_apt_release "${work}"
  fi
  keys__publish
  log__info "rekey ${fmt}: done ($(target__url))"
}

[[ "$#" -eq 2 && ("$1" == rpm || "$1" == deb) ]] || log__fatal "usage: rekey.sh <rpm|deb> <outdir>"
main "$@"
