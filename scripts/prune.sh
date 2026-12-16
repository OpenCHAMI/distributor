#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# Prune one format. Only removes.
#
#   prune.sh <rpm|deb> <outdir>
#
# Decides, from state, which published packages to remove: those admitted with a denied repo key,
# then the retention policy over the rest; plus any package file on the target that state
# doesn't list as published (left by a run that died mid-publish, or a state reset). Rewrites
# the repository metadata without them and deletes their files. Writes
# <outdir>/prune-<format>.json for record.
#
# Environment: ARCHIVE_GPG_KEY, AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY (required);
#   ARCHIVE_GPG_PASSPHRASE (optional).
source "$(dirname "$0")/lib/base.sh"
source "$(dirname "$0")/lib/config.sh"
source "$(dirname "$0")/lib/keys.sh"
source "$(dirname "$0")/lib/package.sh"
source "$(dirname "$0")/lib/metadata.sh"
source "$(dirname "$0")/lib/state.sh"
source "$(dirname "$0")/lib/target.sh"

################################################################################
# A format's published packages admitted with a denied repo key.
# Arguments:
#   <rpm|deb>
# Outputs:
#   [{release, repo, format, name, filename, signed_with, signed_sha256, fingerprint}] as JSON
#   on stdout.
################################################################################
published_packages_with_denied_key() {
  state__json | base__jq -c --argjson cfg "$(config__get .repos)" --arg fmt "$1" \
    'import "state" as state;
      state::published_packages_with_denied_key($cfg) | map(select(.format == $fmt))'
}

################################################################################
# A format's other published packages that retention drops.
# Arguments:
#   <rpm|deb> <denied (published_packages_with_denied_key)>
# Outputs:
#   The packages as JSON on stdout.
################################################################################
packages_pruned_by_retention() {
  state__json | base__jq -c --argjson cfg "$(config__get .repos)" --arg fmt "$1" \
    --argjson denied "$2" '
    import "state" as state; import "retention" as retention;
    state::published_packages | map(select(.format == $fmt)
      | select(. as $p | $denied | any(.release == $p.release and .filename == $p.filename) | not))
    | retention::apply($cfg) | map(select(.keep | not))'
}

################################################################################
# Writes the delta for record: a pruned patch per package, and the denied ones for their issues.
# Arguments:
#   <rpm|deb> <outdir> <pruned (packages_pruned_by_retention)>
#   <denied (published_packages_with_denied_key)>
################################################################################
write_prune_delta() {
  jq -n --arg fmt "$1" --argjson pruned "$3" --argjson denied "$4" '
    {format: $fmt,
     patches: ([$pruned[] | {release, filename, status: "pruned", reason: "retention"}]
       + [$denied[]
          | {release, filename, status: "pruned", reason: "denied repo key \(.fingerprint)"}]),
     denied: $denied}' > "$2/prune-$1.json"
}

################################################################################
# A format's published packages' paths on the target.
# Arguments:
#   <rpm|deb>
# Outputs:
#   The paths on stdout, one per line.
################################################################################
published_package_paths() {
  local fmt="$1" name filename signed_with signed_sha256
  while IFS=$'\t' read -r name filename signed_with signed_sha256; do
    package__target_path "${fmt}" "${name}" "${filename}" "${signed_with}" "${signed_sha256}"
  done < <(state__json | base__jq -r --arg fmt "${fmt}" 'import "state" as state;
    state::published_packages[] | select(.format == $fmt)
    | [.name, .filename, .signed_with // "", .signed_sha256 // ""] | @tsv')
}

################################################################################
# A format's package files on the target that state doesn't list as published.
# Arguments:
#   <rpm|deb>
# Outputs:
#   Their paths on stdout, one per line.
################################################################################
orphan_package_paths() {
  local fmt="$1" pkgdir
  if [[ "${fmt}" == rpm ]]; then pkgdir=rpm/packages; else pkgdir=deb/pool; fi
  comm -23 <(target__file_list_tree "${pkgdir}" | sort) <(published_package_paths "${fmt}" | sort)
}

################################################################################
# The orphans whose filename no published package has: their metadata entries go. The others
# are earlier copies of a published package (moved by rekey, or left by a retried publish), and
# that filename's entry points at the current copy, which stays.
# Arguments:
#   <rpm|deb> [orphan path]...
# Outputs:
#   Their paths on stdout, one per line.
################################################################################
orphans_with_unpublished_filename() {
  local fmt="$1" f
  local -A published=()
  shift
  while IFS= read -r f; do published["${f}"]=1; done < <(state__json \
    | base__jq -r --arg fmt "${fmt}" 'import "state" as state;
      state::published_packages[] | select(.format == $fmt) | .filename')
  for f in "$@"; do [[ -n "${published[${f##*/}]:-}" ]] || echo "${f}"; done
}

################################################################################
# Deletes the removed packages' files and the orphans from the target.
# Arguments:
#   <rpm|deb> <remove (JSON)> [orphan path]...
################################################################################
delete_package_files() {
  local fmt="$1" remove="$2" name filename signed_with signed_sha256 f
  shift 2
  while IFS=$'\t' read -r name filename signed_with signed_sha256; do
    target__file_delete "$(package__target_path "${fmt}" "${name}" "${filename}" "${signed_with}" \
      "${signed_sha256}")"
  done < <(jq -r '.[] | [.name, .filename, .signed_with // "", .signed_sha256 // ""] | @tsv' \
    <<< "${remove}")
  for f in "$@"; do target__file_delete "${f}"; done
}

################################################################################
# Prunes one format: decides what to remove, writes the delta, then rewrites the metadata
# without it before deleting the files, so metadata never points at a missing file.
# Arguments:
#   <rpm|deb> <outdir>
################################################################################
main() {
  local fmt="$1" out denied pruned remove work meta
  local -a orphans unlisted
  base__env_require ARCHIVE_GPG_KEY AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
  mkdir -p "$2"
  out="$(cd "$2" && pwd)"
  denied="$(published_packages_with_denied_key "${fmt}")"
  pruned="$(packages_pruned_by_retention "${fmt}" "${denied}")"
  write_prune_delta "${fmt}" "${out}" "${pruned}" "${denied}"
  remove="$(jq -c -s 'add' <<< "${pruned} ${denied}")"

  mapfile -t orphans < <(orphan_package_paths "${fmt}")
  if [[ "$(jq length <<< "${remove}")" -eq 0 && "${#orphans[@]}" -eq 0 ]]; then
    log__info "prune ${fmt}: nothing to remove"
    return
  fi
  log__info "prune ${fmt}: $(jq length <<< "${pruned}") by retention," \
    "$(jq length <<< "${denied}") for a denied repo key, ${#orphans[@]} not in state"

  keys__archive_load
  work="$(mktemp -d)"
  mapfile -t unlisted < <(orphans_with_unpublished_filename "${fmt}" "${orphans[@]}")
  metadata__excludes "${fmt}" "${remove}" "${unlisted[@]}" > "${work}/excludes"
  meta="$(metadata__build "${fmt}" "${work}" "${work}/new" "${work}/excludes")"
  metadata__write "${fmt}" "${meta}"
  delete_package_files "${fmt}" "${remove}" "${orphans[@]}"
  log__info "prune ${fmt}: done ($(target__url))"
}

[[ "$#" -eq 2 ]] || log__fatal "usage: prune.sh <rpm|deb> <outdir>"
[[ "$1" == rpm || "$1" == deb ]] || log__fatal "unknown format: $1"
main "$@"
