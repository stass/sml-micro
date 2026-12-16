#!/bin/sh
# Negative compile tests: each sample *.ml in the current directory must
# fail to compile against the compiler's libraries, with a message that
# contains the text its first line states as (* expect-error: TEXT *).
# Usage: expect_error.sh OCAMLC INCLUDE_DIR...
set -eu

ocamlc=$1
shift
includes=
for dir in "$@"; do
  includes="$includes -I $dir"
done

failed=0
for sample in *.ml; do
  expected=$(sed -n '1s/^(\* expect-error: \(.*\) \*)$/\1/p' "$sample")
  if [ -z "$expected" ]; then
    echo "$sample: no expect-error line" >&2
    failed=1
    continue
  fi
  # shellcheck disable=SC2086 # includes is a list of words
  if output=$("$ocamlc" $includes -c "$sample" 2>&1); then
    echo "$sample: compiled, but should fail with: $expected" >&2
    failed=1
  elif ! printf '%s\n' "$output" | grep -F -q -- "$expected"; then
    echo "$sample: failed without the expected message: $expected" >&2
    printf '%s\n' "$output" >&2
    failed=1
  fi
done
exit "$failed"
