# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# config/distributor.yaml (input, as JSON).

# The errors from the config checks its schema can't express: [message].
def validation_errors:
  .target.s3 as $s
  | [if ($s.metadata_max_age // 0) > 0 and ($s.removal_delay // 0) <= $s.metadata_max_age then
       "target.s3.removal_delay (\($s.removal_delay)) must be more than"
       + " target.s3.metadata_max_age (\($s.metadata_max_age)), so files outlive the cached"
       + " metadata listing them"
     else empty end];

# Fills each repo's omitted settings with their defaults from the schema ($schema).
def fill_repo_defaults($schema):
  ($schema.properties.repos.additionalProperties.properties
    | with_entries(select(.value | has("default")) | .value |= .default)) as $d
  | .repos |= map_values($d + .);
