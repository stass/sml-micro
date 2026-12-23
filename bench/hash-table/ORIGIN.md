# hash-table: origin

- **Source**: ours, with no outside source; the hash of a text is FNV-1a, by
  Fowler, Noll and Vo, which is in the public domain.
- **License**: BSD-2-Clause, as the repository.

## The two versions

- `hash_table.sml`: one polymorphic table, a record with the hash and the
  equality of its keys; a bucket is an immutable list of pairs.
- `hash_table.c`: one table with function pointers for its kind of key; a
  bucket is a linked list changed in place. An entry owns its text. A new
  entry goes to the end of its bucket, in `hash_table.sml` to the front, as
  each form of list has it, so a look-up may pass other entries first.

## Sizes and check value

- Harness: unit iteration, check 38433.
- Problem size: 500 keys of each kind, in a table that starts with 8 buckets
  and doubles.
- The check value is a checksum of the values found, of the keys deleted
  and of the entries left.
- Iterations: `iterations` in `hash_table.sml`, the first argument of
  `hash_table.c` (default 1).
- The evaluator, the compiled image and the C version give the check
  value (`make check C=bench-programs`).
