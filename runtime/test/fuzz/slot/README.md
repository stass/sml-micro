# Findings of the app slot's readers' fuzz target

Inputs that once broke a promise of the readers of the app slot's header, the identity line or the report (`runtime/test/fuzz_slot.h`), one file each, as `make soak` found them; the first byte chooses the reader. `test_slot` reads every file here on every run of the runtime's tests.
