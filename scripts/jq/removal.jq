# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# Delayed removal: files the metadata stops listing stay on the target until
# target.s3.removal_delay has passed ($cutoff: now minus the delay, Unix seconds), for clients and
# caches still holding the metadata that listed them.

# The files of a directory that each metadata write writes whole (input: [{name, at}]) that
# aren't in $referenced and stopped being referenced at or before $cutoff. A file stopped being
# referenced at the first write after its own last one: no earlier than the oldest file written
# more than a minute after it (a write takes seconds, and a file rewritten since only moves that
# later, so the delay is never cut short).
def superseded_due($referenced; $cutoff):
  . as $files
  | [.[] | select(.name as $n | $referenced | any(. == $n) | not) | . as $f
      | ([$files[].at | select(. > $f.at + 60)] | min) as $next
      | select($next != null and $next <= $cutoff) | .name];

# The earlier copies of listed packages, among $orphans (paths), whose current copy (the listed
# path in $listed with the same filename) was written at or before $cutoff: when that copy was
# written, the metadata moved to it. Input: the files with times, [{key, at}].
def stale_copies_due($orphans; $listed; $cutoff):
  (map({key, value: .at}) | from_entries) as $at
  | ($listed | map({key: split("/")[-1], value: .}) | from_entries) as $current
  | [$orphans[] | $current[split("/")[-1]] as $c
      | select($c != null and $at[$c] != null and $at[$c] <= $cutoff)];
