# SPDX-FileCopyrightText: © 2026 OpenCHAMI a Series of LF Projects, LLC
# SPDX-License-Identifier: MIT

# aws s3api list-objects-v2 output (input).

# Its files, each with its name under $prefix and when it was last written:
# [{key, name, at (Unix seconds)}].
def files_with_times($prefix):
  [(.Contents // [])[]
    | {key: .Key, name: (.Key | ltrimstr($prefix)),
       at: (.LastModified | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601)}];
