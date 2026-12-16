#!/usr/bin/env bash
# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# Prune one format. Only removes.
#
#   prune.sh <rpm|deb> <outdir>
#
# Decides, from state, which published packages to remove: those admitted with a denied repo key,
# then the retention policy over the rest; plus any package file on the target that state
# doesn't list (left by a run that died mid-publish, a state reset, or an earlier copy). Rewrites
# the repository metadata without them and deletes their files: a denied key's right away, the
# rest once target.s3.removal_delay has passed. Writes <outdir>/prune-<format>.json for record.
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
# A format's packages scheduled for deletion whose delete_after has passed.
# Arguments:
#   <rpm|deb>
# Outputs:
#   The packages as JSON on stdout.
################################################################################
scheduled_packages_due() {
  state__json | base__jq -c --arg fmt "$1" --argjson now "$(date -u +%s)" '
    import "state" as state;
    state::prune_scheduled_packages
    | map(select(.format == $fmt and (.delete_after | fromdateiso8601) <= $now))'
}

################################################################################
# Writes the delta for record: a patch per package leaving the metadata (pruned, or for
# retention with a removal delay, prune_scheduled until delete_after), a pruned patch per
# scheduled package now deleted, and the denied ones for their issues.
# Arguments:
#   <rpm|deb> <outdir> <pruned (packages_pruned_by_retention)>
#   <denied (published_packages_with_denied_key)> <due (scheduled_packages_due)>
#   <removal delay>
################################################################################
write_prune_delta() {
  jq -n --arg fmt "$1" --argjson pruned "$3" --argjson denied "$4" --argjson due "$5" \
    --argjson delay "$6" --argjson now "$(date -u +%s)" '
    {format: $fmt,
     patches: ([$pruned[] | {release, filename, reason: "retention"}
         + if $delay == 0 then {status: "pruned"}
           else {status: "prune_scheduled", delete_after: ($now + $delay | todate)} end]
       + [$denied[]
          | {release, filename, status: "pruned", reason: "denied repo key \(.fingerprint)"}]
       + [$due[] | {release, filename, status: "pruned"}]),
     denied: $denied}' > "$2/prune-$1.json"
}

################################################################################
# A format's package directory on the target.
# Arguments:
#   <rpm|deb>
# Outputs:
#   The directory on stdout.
################################################################################
package_dir() {
  if [[ "$1" == rpm ]]; then echo rpm/packages; else echo deb/pool; fi
}

################################################################################
# The paths on the target of a format's packages state lists there: published, or scheduled for
# deletion.
# Arguments:
#   <rpm|deb>
# Outputs:
#   The paths on stdout, one per line.
################################################################################
listed_package_paths() {
  local fmt="$1" name filename signed_with signed_sha256
  while IFS=$'\t' read -r name filename signed_with signed_sha256; do
    package__target_path "${fmt}" "${name}" "${filename}" "${signed_with}" "${signed_sha256}"
  done < <(state__json | base__jq -r --arg fmt "${fmt}" 'import "state" as state;
    (state::published_packages + state::prune_scheduled_packages)[] | select(.format == $fmt)
    | [.name, .filename, .signed_with // "", .signed_sha256 // ""] | @tsv')
}

################################################################################
# A format's package files on the target that state doesn't list there.
# Arguments:
#   <rpm|deb>
# Outputs:
#   Their paths on stdout, one per line.
################################################################################
orphan_package_paths() {
  comm -23 <(target__file_list_tree "$(package_dir "$1")" | sort) \
    <(listed_package_paths "$1" | sort)
}

################################################################################
# The orphans whose filename no listed package has (left by a run that died mid-publish, or a
# state reset): their metadata entries go and their files are deleted right away. The others
# are earlier copies of a listed package (moved by rekey, or left by a retried publish): that
# filename's entry points at the current copy, which stays (stale_copies_due).
# Arguments:
#   <rpm|deb> [orphan path]...
# Outputs:
#   Their paths on stdout, one per line.
################################################################################
orphans_with_unlisted_filename() {
  local fmt="$1" f
  local -A listed=()
  shift
  while IFS= read -r f; do listed["${f##*/}"]=1; done < <(listed_package_paths "${fmt}")
  for f in "$@"; do [[ -n "${listed[${f##*/}]:-}" ]] || echo "${f}"; done
}

################################################################################
# The orphans that are earlier copies of a listed package, once the removal delay has passed
# since the metadata moved to the current copy (removal::stale_copies_due).
# Arguments:
#   <rpm|deb> <removal delay> [orphan path]...
# Outputs:
#   Their paths on stdout, one per line.
################################################################################
stale_copies_due() {
  local fmt="$1" delay="$2"
  shift 2
  [[ "$#" -gt 0 ]] || return 0
  target__file_list_tree_times "$(package_dir "${fmt}")" | base__jq -r \
    --argjson cutoff "$(($(date -u +%s) - delay))" \
    --argjson listed "$(listed_package_paths "${fmt}" | jq -R . | jq -cs .)" \
    'import "removal" as removal; removal::stale_copies_due($ARGS.positional; $listed; $cutoff)[]' \
    --args "$@"
}

################################################################################
# Deletes packages' files and other paths from the target.
# Arguments:
#   <rpm|deb> <packages (JSON)> [path]...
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
# Prunes one format: decides what leaves the metadata and which files to delete, writes the
# delta, then rewrites the metadata (when anything leaves it) before deleting the files, so
# metadata never points at a missing file. Files leave target.s3.removal_delay after the
# metadata stops listing them, for clients still holding it, but a denied repo key's go now.
# Arguments:
#   <rpm|deb> <outdir>
################################################################################
main() {
  local fmt="$1" out delay denied pruned due remove delete work meta
  local -a orphans unlisted stale
  base__env_require ARCHIVE_GPG_KEY AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY
  mkdir -p "$2"
  out="$(cd "$2" && pwd)"
  delay="$(config__get .target.s3.removal_delay)"
  denied="$(published_packages_with_denied_key "${fmt}")"
  pruned="$(packages_pruned_by_retention "${fmt}" "${denied}")"
  due="$(scheduled_packages_due "${fmt}")"
  write_prune_delta "${fmt}" "${out}" "${pruned}" "${denied}" "${due}" "${delay}"
  remove="$(jq -c -s 'add' <<< "${pruned} ${denied}")"
  delete="$(jq -c -s --argjson delay "${delay}" \
    '.[1] + .[2] + (if $delay == 0 then .[0] else [] end)' <<< "${pruned} ${denied} ${due}")"

  mapfile -t orphans < <(orphan_package_paths "${fmt}")
  mapfile -t unlisted < <(orphans_with_unlisted_filename "${fmt}" "${orphans[@]}")
  mapfile -t stale < <(stale_copies_due "${fmt}" "${delay}" "${orphans[@]}")
  if [[ "$(jq length <<< "${remove}")" -eq 0 && "$(jq length <<< "${delete}")" -eq 0 \
    && "${#unlisted[@]}" -eq 0 && "${#stale[@]}" -eq 0 ]]; then
    log__info "prune ${fmt}: nothing to remove"
    return
  fi
  log__info "prune ${fmt}: $(jq length <<< "${pruned}") by retention," \
    "$(jq length <<< "${denied}") for a denied repo key, $(jq length <<< "${due}") due," \
    "${#unlisted[@]} not in state, ${#stale[@]} earlier copies"

  if [[ "$(jq length <<< "${remove}")" -gt 0 || "${#unlisted[@]}" -gt 0 ]]; then
    keys__archive_load
    work="$(mktemp -d)"
    metadata__excludes "${fmt}" "${remove}" "${unlisted[@]}" > "${work}/excludes"
    meta="$(metadata__build "${fmt}" "${work}" "${work}/new" "${work}/excludes")"
    metadata__write "${fmt}" "${meta}"
  fi
  delete_package_files "${fmt}" "${delete}" "${unlisted[@]}" "${stale[@]}"
  log__info "prune ${fmt}: done ($(target__url))"
}

[[ "$#" -eq 2 ]] || log__fatal "usage: prune.sh <rpm|deb> <outdir>"
[[ "$1" == rpm || "$1" == deb ]] || log__fatal "unknown format: $1"
main "$@"
