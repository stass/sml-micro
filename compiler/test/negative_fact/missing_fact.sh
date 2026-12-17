#!/bin/sh
# Negative compile test of lowering's fact about each primitive (design 8,
# "Primitives"): Primitive_lowering.form, compiled against the closed set
# of primitives with one member more, does not compile, and names the new
# member.  The same compile against the set as it is must pass, so a
# failure is the missing fact and not the harness.
# Usage: missing_fact.sh OCAMLC PRIMITIVE_MLI FACT_MLI FACT_ML INCLUDE_DIR...
set -eu

ocamlc=$1
primitive_mli=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
fact_mli=$(cd "$(dirname "$3")" && pwd)/$(basename "$3")
fact_ml=$(cd "$(dirname "$4")" && pwd)/$(basename "$4")
shift 4
includes=
for dir in "$@"; do
  includes="$includes -I $(cd "$dir" && pwd)"
done
# A copy of the flag set of the root dune file, which every compiler
# module is built with; a default case in the fact fails under it too.
flags='-w @a-40-42-58 -strict-sequence -strict-formats -short-paths'

# compile DIR: Primitive's interface, then the fact, in DIR, which ocamlc
# searches before the include directories.
compile() {
  # shellcheck disable=SC2086 # includes and flags are lists of words
  (cd "$1" && "$ocamlc" $flags $includes -c primitive.mli &&
    "$ocamlc" $flags $includes -c primitive_lowering.mli &&
    "$ocamlc" $flags $includes -c primitive_lowering.ml)
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/as_is" "$work/with_member"
cp "$primitive_mli" "$work/as_is/primitive.mli"
cp "$fact_mli" "$fact_ml" "$work/as_is"
cp "$fact_mli" "$fact_ml" "$work/with_member"
sed 's/^type t = Overloaded of Overload.t | Named of named$/& | Seeded_member/' \
  "$primitive_mli" >"$work/with_member/primitive.mli"
if ! grep -q Seeded_member "$work/with_member/primitive.mli"; then
  echo "missing_fact.sh: the declaration of Primitive.t was not found" >&2
  exit 1
fi

if ! output=$(compile "$work/as_is" 2>&1); then
  echo "missing_fact.sh: the fact does not compile against the set as it is" >&2
  printf '%s\n' "$output" >&2
  exit 1
fi
if output=$(compile "$work/with_member" 2>&1); then
  echo "missing_fact.sh: the fact compiled with a member it states nothing for" >&2
  exit 1
fi
if ! printf '%s\n' "$output" | grep -q 'Seeded_member'; then
  echo "missing_fact.sh: failed, but not for the missing member:" >&2
  printf '%s\n' "$output" >&2
  exit 1
fi
