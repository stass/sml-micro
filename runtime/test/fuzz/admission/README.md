# Fuzz findings: admission

Inputs that made the admission fuzz target (`runtime/test/fuzz_admission.c`, input format in `fuzz_admission.h`) crash or report under ASan and UBSan, one raw file each, kept after the fix. `test_fuzz_admission` replays every file here in the gate. The seed corpus is not here: it is the admission vectors that `tools/gen/vectors.rb` generates from `spec/isa` and `spec/image`.
